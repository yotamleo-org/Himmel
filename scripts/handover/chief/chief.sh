#!/usr/bin/env bash
# launch-guard-ok-file: folder checked by launch-guard-check.sh in chief.sh
# scripts/handover/chief/chief.sh — start or hand over a chief session
#
# A chief is a long-running headed Claude session that holds a queue lock
# on its own handover document, runs monitors, dispatches implementation
# workers, acts on the rulings on their questions, merges on GO, and arms its own
# successor when its context fills. This script packages what an operator used to do
# by hand:
#   chief.sh new  — write the chief doc + acquire its queue lock, print
#                     the launch line.
#   chief.sh next — write the successor's doc stub, write the predecessor's
#                     HANDOFF skeleton, print the launch line.
#   chief.sh wrap — the predecessor's WRAPPED + lock release, refused while
#                     it has live subagents.
#
# Env seams: HANDOVER_DIR / USER_SLUG / JIRA_PROJECT_KEY (via .env, see
# load-dotenv.sh); CHIEF_BUCKET, CHIEF_DOC, CHIEF_MODEL,
# CHIEF_FILL_PERCENT, CHIEF_TEMPLATE_DIR, CHIEF_WORK_DIR (default:
# $XDG_RUNTIME_DIR/himmel-chief when set and owned by this uid, else
# ${TMPDIR:-/tmp}/himmel-chief-<uid>; an override is validated the same as
# the default — see below), CHIEF_HEADED_ARM, ACTION_ZERO_SCRIPT (the
# action-zero.sh that `next` pre-computes into the successor doc),
# ACTION_ZERO_SECS (its bound, default 300),
# CHIEF_ARM_FOREGROUND (test seam: run the arm in the foreground instead of
# detaching it).
# Each CHIEF_* env seam above, and CHIEF_CONTEXT and CHIEF_BUS_*, still reads
# its old name, CONSOLE_*.
# Flag seams: --name (both commands; on next it selects which chief
# succession to continue) --arm --dry-run --model --bucket --prefix --project
# --deadline-min --doc
# --project (both commands; plugin /chief from any repo -- points at a repo
# that is NOT this himmel checkout, e.g. run from ~/Websites: bucket/prefix
# derive from it instead of himmel's own repo basename/JIRA_PROJECT_KEY, and
# an --arm session opens there, not in himmel)
# --date (next only; overrides the day used for the SUCCESSOR's own name --
# letting a 23:5x chief pre-mint tomorrow's A without
# waiting for midnight; passing --date always starts that day's succession at A,
# while omitting it continues the predecessor's own bijective sequence (Z ->
# AA -> ... -> ZZ) regardless of whether the calendar day rolled over since).
# See `-h`/`--help` for the full surface.
#
# Exit codes: 0 ok; 1 usage/state error (letters A-Z, AA-ZZ exhausted (past
# ZZ), no predecessor found, an unresolved {{PLACEHOLDER}} survived a
# render); 2 unresolved handover root / user slug / a missing template file
# / no sha256 hasher available to derive the per-chain digest
# / a malformed --date value; 3
# the work dir (default or CHIEF_WORK_DIR) exists but is a symlink, is not
# owned by this user, is group/other-writable, or could not be created; 4 `wrap` refused: this session has a live in-process
# subagent, or live-subagents.sh could not prove it has none; 5 `wrap` refused:
# this session has a live non-harness process (wrap-subtree-check.sh WITHHELD),
# other than its own chief-wait.sh waiter, or that check could not run;
# 6 `next` refused: a Results bullet quotes an operator ruling (verbatim) that
# the decisions: line does not hold; 7 `next` refused: the outgoing doc has no
# real `## Current direction` block; 10 `next` refused: a launch still writes to the
# predecessor's fleet manifest after the CHIEF_NEXT_LAUNCH_WAIT wait, or that manifest
# is unreadable; 11 `next` or `wrap` refused: the HANDOFF cannot be read, or a numbered
# item of it carries no owed-row id (o<N>) and no (closed) mark; 12 `next` refused: a live-silent
# worker has no SILENT-ACTED bullet after its SILENT-ACT bullet in the outgoing doc; 18 `--project` refused: the project folder would not load the
# himmel guard hooks (UNGUARDED_LAUNCH_OK=1 in the launching shell starts it with one WARN).
#
# Platform guard: POSIX bash 3.2+; --arm launches through
# konsole via headed-arm.sh (Linux/KDE), or the konsole-macos.sh shim on macOS.
set -Eeuo pipefail
CHIEF_LAST_ERR=""; NEXT_STUB_DOC=""; NEXT_STUB_STAGED=""
trap 'CHIEF_LAST_ERR="line $LINENO (exit $?): $BASH_COMMAND"' ERR
_chief_exit() {
    local rc=$? f
    set +e
    [ "$rc" -eq 0 ] || [ -z "${CHIEF_LAST_ERR:-}" ] || printf 'chief.sh: failed at %s\n' "$CHIEF_LAST_ERR" >&2
    for f in "${NEXT_STUB_DOC:-}" "${NEXT_STUB_STAGED:-}"; do [ -z "$f" ] || rm -f "$f"; done
}
trap _chief_exit EXIT

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=../../lib/worker-tail-status.sh
. "$HERE/../../lib/worker-tail-status.sh"
# the manifest worker array is `workers`; a manifest not yet rewritten holds the pre-rename `legs`, read only while legacy names are on
# shellcheck source=../../lib/prim.sh
. "$HERE/../../lib/prim.sh"
# shellcheck source=../../lib/legacy-names.sh
. "$HERE/../../lib/legacy-names.sh"
# shellcheck source=../../lib/worker-identity.sh
. "$HERE/../../lib/worker-identity.sh"
if legacy_names_on; then JQ_W='def W: (.workers // .legs);'; else JQ_W='def W: .workers;'; fi

# The launch line below is PASTED by an operator, and the terminal
# they paste it into was itself spawned from a claude session -- so
# CLAUDE_CODE_CHILD_SESSION=1, CLAUDE_PID and CLAUDE_CODE_SESSION_ID are live in
# that shell, and so are the CLAUDE_CODE_MESSAGING_SOCKET and _TOKEN of the
# spawning session and, from a background session, its CLAUDE_JOB_DIR (a
# session that carries it adopts every name written to that job, so one
# /rename renames them all). A chief that adopts the first three writes no
# transcript and cannot read its own context fill, which is the signal its
# handover contract runs on.
# headed-arm.sh scrubs these on the --arm path; the printed line
# was missed, so an un-armed chief silently became a throwaway child session.
# Keep this identical to headed-arm.sh's env prefix.
# shellcheck source=../../lib/subagent-caps.sh
. "$HERE/../../lib/subagent-caps.sh"
CHIEF_LAUNCH_ENV="env -u CLAUDE_CODE_CHILD_SESSION -u CLAUDE_PID -u CLAUDE_CODE_SESSION_ID -u CLAUDE_CODE_MESSAGING_SOCKET -u CLAUDE_CODE_MESSAGING_TOKEN -u CLAUDE_JOB_DIR -u NO_COLOR ${SUBAGENT_CAPS_ENV[*]} CLAUDE_CODE_FORCE_SESSION_PERSISTENCE=1"
# shellcheck source=../../lib/load-dotenv.sh
# shellcheck disable=SC1091
. "$HERE/../../lib/load-dotenv.sh"
# shellcheck source=../../lib/user-slug.sh
# shellcheck disable=SC1091
. "$HERE/../../lib/user-slug.sh"
# shellcheck source=../../lib/handover-path.sh
# shellcheck disable=SC1091
. "$HERE/../../lib/handover-path.sh"
. "$HERE/../../lib/chief-context.sh"
# shellcheck source=../../lib/claude-version.sh
. "$HERE/../../lib/claude-version.sh"
# shellcheck source=../../lib/git-clean.sh
# shellcheck disable=SC1091
. "$HERE/../../lib/git-clean.sh"
# Pin to this script's OWN checkout, never the caller's CWD repo
# (load_dotenv with no --root resolves via the process CWD's git repo — see
# usage-preflight.sh for the failure mode).
load_dotenv --root "$(_load_dotenv_primary_for "$HERE/../../..")" HANDOVER_DIR USER_SLUG JIRA_PROJECT_KEY

ALPHABET="ABCDEFGHIJKLMNOPQRSTUVWXYZ"

usage() {
    cat <<'USAGE'
usage: chief.sh new  [--name <slug>] [--arm] [--dry-run] [--model <m>]
                       [--bucket <b>] [--prefix <P>] [--project <dir>]
                       [--deadline-min <n>] [--context <1m|standard>]
       chief.sh next [--doc <path>] [--date <YYYY-MM-DD>] [--name <slug>]
                       [--arm] [--dry-run] [--model <m>] [--bucket <b>]
                       [--prefix <P>] [--project <dir>] [--deadline-min <n>]
                       [--context <1m|standard>] [--no-relay-on-live]
                       [--reason <text>]
       chief.sh wrap <chief-doc> <release-token> [<text>]
       chief.sh overflow --doc <chief-doc>
       chief.sh -h|--help

overflow (read-only) lists the queue: segments that next shortened or moved out of the
doc, and that queue-prune.sh dropped, from the history files beside the doc.

wrap (the predecessor's last step, run from its own session) writes the
WRAPPED bullet and releases the lock, and refuses (exit 4, nothing written)
while this session has a live in-process subagent. next and wrap refuse
(exit 11) while a numbered item of the chief's -HANDOFF.md carries neither an
owed-row id (o<N>, printed by owe.sh add) nor the mark (closed). next also refuses
(exit 12) while the chief doc holds a SILENT-ACT <worker> live-silent bullet with no
SILENT-ACTED <worker> unblocked|relaunched|closed bullet after it, and (exit 13)
while an open RESUME doc's ticket has no live worker, no open PR and no
`pool-disposition: <KEY> ... wake=pr:<n>|done:<KEY>` line in the Live state.

Supervisor sessions (consoles) default to 1m. --context overrides CHIEF_CONTEXT and the default;
--context standard or CHIEF_CONTEXT=standard opts down to 200000.

next leaves a marker beside the outgoing console's inbox; its chief-wait.sh waiter
then wakes the outgoing console ONCE, when the successor holds its queue lock, with
relay-batch.sh's SENDMESSAGE lines, so the outgoing console need not ask before
relaying. It sends nothing itself. --no-relay-on-live (next only) leaves no marker;
--relay-on-live is the default and stays accepted.
next --arm fires the successor's start signal itself: a detached watcher touches it
once the HANDOFF holds no `<...>` placeholder, or CHIEF_SIGNAL_GRACE_SEC (default
300) seconds after next, whichever comes first. A hand touch only fires it sooner.
next appends the outgoing shift's load row to the bucket's load record
(chief-kit/chief-load-row.sh); --reason (next only) is the handover reason it records.
chief-kit/chief-load-report.py <bucket> prints tokens per live worker-hour and T(N) from it.
--name on next selects which supervisor-session succession to continue; defaults to the name
implied by --doc's own basename when --doc is given and --name is not,
else "chief". A name must be "chief" or end in "-chief"; a pre-rename
"console" / "*-console" name maps to its chief spelling, and every lookup
still finds a predecessor doc that carries the console spelling.
--date on next overrides the day used for the successor's own name and
starts that day's succession at letter A; without --date the successor
continues the predecessor's own bijective letter sequence (rolling past Z
into AA, AB, ... as needed) regardless of whether the calendar day has
rolled over since.
--project points chief.sh at a repo that is NOT this himmel checkout
(plugin /chief from any repo); bucket/prefix derive from it instead of
himmel's own repo basename/JIRA_PROJECT_KEY. The console session itself
always stays in this himmel checkout -- --project is recorded as data in
the console doc, and a worker session for the project is dispatched into it explicitly
with WORKER_SESSION_REPO=<path>.
--bucket/--prefix still override it when given.
USAGE
}

err() { CHIEF_LAST_ERR=""; echo "console: $*" >&2; }

# slugify <value> -- lowercase, non-alnum runs -> '-', trim leading/trailing
# '-'. Mirrors user-slug.sh's _user_slug_slugify (bucket-name convention).
slugify() {
    printf '%s' "$1" | tr '[:upper:]' '[:lower:]' | sed -E 's/[^a-z0-9]+/-/g; s/^-+//; s/-+$//'
}

# resolve_repo -- the primary checkout root (parent of the shared git-common
# dir), which resolves correctly from a plain checkout OR a linked worktree.
# Anchored on THIS script's own location ($HERE), never the cwd: the plugin
# /chief runs it with the cwd in a FOREIGN repo, and the template, kit and
# queue-lock.sh below must be himmel's, not that repo's.
resolve_repo() {
    local common
    if common="$(git_clean -C "$HERE" rev-parse --path-format=absolute --git-common-dir 2>/dev/null)"; then
        (cd "$(dirname "$common")" && pwd)
        return 0
    fi
    (cd "$HERE/../../.." && pwd)
}

# next_letter <A-Z or AA-ZZ> -- bijective base-26 successor: A..Y -> next
# letter, Z -> AA (same-day rollover past Z), AA..AY -> next
# second letter, AZ -> BA, ..., YZ -> ZA. Fails (rc=1, no stdout) at ZZ, the
# cap -- a third letter is out of scope.
next_letter() {
    local cur="$1"
    [ "$cur" = "ZZ" ] && return 1
    if [ "${#cur}" -eq 1 ]; then
        if [ "$cur" = "Z" ]; then
            printf '%s' "AA"
            return 0
        fi
        local before="${ALPHABET%%"$cur"*}"
        printf '%s' "${ALPHABET:$((${#before} + 1)):1}"
        return 0
    fi
    local first="${cur:0:1}" second="${cur:1:1}" before
    if [ "$second" = "Z" ]; then
        before="${ALPHABET%%"$first"*}"
        printf '%s' "${ALPHABET:$((${#before} + 1)):1}A"
    else
        before="${ALPHABET%%"$second"*}"
        printf '%s' "$first${ALPHABET:$((${#before} + 1)):1}"
    fi
}

# letter_value <A-Z or AA-ZZ> -- numeric rank (A=1 .. Z=26, AA=27 .. ZZ=702).
# Lexical string comparison puts "AA" before "B" even though AA is the
# LATER letter -- anywhere the code needs the "highest" letter, compare
# this value, never the raw string.
letter_value() {
    local s="$1" p
    if [ "${#s}" -eq 1 ]; then
        p="${ALPHABET%%"$s"*}"
        printf '%s' $(( ${#p} + 1 ))
        return 0
    fi
    local a="${s:0:1}" b="${s:1:1}" pa pb
    pa="${ALPHABET%%"$a"*}"
    pb="${ALPHABET%%"$b"*}"
    printf '%s' $(( 26 + ${#pa} * 26 + ${#pb} + 1 ))
}
# letter_key <date> <letters>: sets REPLY to the date+letter ranking key without a
# subshell (the bare-next discovery calls it once per doc in the handover tree).
letter_key() {
    local s="$2" p pa pb v
    if [ "${#s}" -eq 1 ]; then
        p="${ALPHABET%%"$s"*}"; v=$(( ${#p} + 1 ))
    else
        pa="${ALPHABET%%"${s:0:1}"*}"; pb="${ALPHABET%%"${s:1:1}"*}"
        v=$(( 26 + ${#pa} * 26 + ${#pb} + 1 ))
    fi
    printf -v REPLY '%s-%03d' "$1" "$v"
}

# render_template <template> <out> KEY VALUE [KEY VALUE ...] -- literal
# {{KEY}} -> VALUE substitution over the whole file (bash parameter
# expansion, not sed s///, so a VALUE containing '/' — every path here —
# never needs escaping). Fails loudly, naming the placeholder, if any
# {{...}} survives in the written output.
render_template() {
    local template="$1" out="$2" leftover n=0
    shift 2
    # One awk pass, literal index()/substr() replacement; the pairs travel in
    # the environment so no value needs escaping ('/', '&', backslash). NOT
    # bash ${var//pat/rep}: bash 3.2 (macOS /bin/bash) is quadratic on this
    # 34 KB UTF-8 template (~60 s per render, 604 s across test-chief.sh),
    # it keeps a quoted replacement's inner quotes literal, and bash 5.2+
    # patsub treats '&' in the replacement as the match.
    while [ "$#" -gt 0 ]; do
        export "RT_K$n=$1" "RT_V$n=$2"
        n=$((n + 1))
        shift 2
    done
    RT_N=$n awk '
        BEGIN { n = ENVIRON["RT_N"] + 0 }
        /^<!-- needed-to-act/ { skip = 1 }
        skip { if ($0 ~ /-->$/) skip = 0; next }
        {
            line = $0
            for (i = 0; i < n; i++) {
                key = "{{" ENVIRON["RT_K" i] "}}"; val = ENVIRON["RT_V" i]
                res = ""
                while ((p = index(line, key)) > 0) {
                    res = res substr(line, 1, p - 1) val
                    line = substr(line, p + length(key))
                }
                line = res line
            }
            print line
        }' "$template" > "$out" || { rm -f "$out"; err "render failed for $template"; exit 1; }
    leftover="$(grep -oE '\{\{[A-Za-z_]+\}\}' "$out" 2>/dev/null | sort -u | head -n 1)" || leftover=""
    if [ -n "$leftover" ]; then
        rm -f "$out"
        err "unresolved placeholder $leftover in $template"
        exit 1
    fi
}

# find_free_letter -- first free letter (bijective base-26: A..Z, AA..ZZ)
# with no existing doc for today+name. Fails (rc=1) past ZZ, the cap.
find_free_letter() {
    local l="A"
    while :; do
        { [ -e "$state_dir/${prefix}-nextleg-${date}${l}-${name}.md" ] || [ -e "$state_dir/${prefix}-nextleg-${date}${l}-${old_name}.md" ]; } || { printf '%s' "$l"; return 0; }
        l="$(next_letter "$l")" || return 1
    done
}

# chief_name -- the chief spelling of a chain name: console to chief,
# <x>-console to <x>-chief; any other name unchanged.
chief_name() {
    case "$1" in
        console) printf 'chief' ;;
        *-console) printf '%s-chief' "${1%-console}" ;;
        *) printf '%s' "$1" ;;
    esac
}

# console_name -- the pre-rename spelling of a chief chain name, which the
# docs and inboxes of a chain armed before the rename still carry.
console_name() {
    case "$1" in
        chief) printf 'console' ;;
        *-chief) printf '%s-console' "${1%-chief}" ;;
        *) printf '%s' "$1" ;;
    esac
}

# Discovery metadata for /chiefs. Best-effort; no Telegram message is sent
# until the new or successor chief actually arms its waiter.
console_metadata() {
    command -v bun >/dev/null 2>&1 || return 0
    bun "$repo/scripts/telegram/chief-route.ts" register "$1" "$bucket" "${project_dir:-$repo}" >/dev/null 2>&1 || true
}

# Set by cmd_next to the outgoing chief's session name; assigned
# here so an ambient value can never name a predecessor.
CHIEF_BUS_PREDECESSOR=""

# console_bus_opted_in -- the chief profile lists himmel-bus in its MCP servers.
# Returns 0 opted in, 1 not opted in, 2 the profile probe itself failed (its
# output is left in bus_probe_out): a broken probe is not an opt-out.
bus_probe_out=""
console_bus_opted_in() {
    local bus_names
    bus_probe_out=""
    bus_names="$(node "${CHIEF_BUS_PROFILES_MJS:-$HERE/../../lanes/plugin-profiles.mjs}" console --mcp-servers 2>&1)" || { bus_probe_out="$bus_names"; return 2; }
    case "$bus_names" in
        *'"himmel-bus"'*) return 0 ;;
    esac
    return 1
}

# bus_warn <log> <text> -- a bus-chain problem goes to stderr AND the launch log,
# which is the only place the operator looks after the chief has detached.
bus_warn() {
    echo "chief.sh: WARN $2" >&2
    printf '%s WARN: %s\n' "$(date +%F_%T)" "$(printf '%s' "$2" | tr '\n' ' ')" >> "$1"
}

# bus_bounded <cli> <args...> -- run the bus CLI, output into bus_out, bounded by
# BUS_EXEC_SECS (default 15) as chief-bus-exec.sh is: the bus takes its chain
# lock with no wait limit, and a stuck lock must never hold the launch. Past the
# limit: TERM, a second's grace, KILL, and 124.
bus_bounded() {
    local cli="$1" secs="${BUS_EXEC_SECS:-15}" tmp pid ticks=0 rc=0
    shift
    case "$secs" in ''|*[!0-9]*) secs=15 ;; esac
    secs=$((10#$secs))
    # bus_captured=0: the output was lost, so it cannot show a name is free.
    bus_captured=1
    tmp="$(mktemp "${TMPDIR:-/tmp}/chief-bus.XXXXXX")" || { tmp=/dev/null; bus_captured=0; }  # swallow-ok: the output only feeds the refusal text
    "$cli" "$@" >"$tmp" 2>&1 &
    pid=$!
    while kill -0 "$pid" 2>/dev/null; do
        if [ "$ticks" -ge $((secs * 10)) ]; then
            kill "$pid" 2>/dev/null || true
            ticks=0
            while kill -0 "$pid" 2>/dev/null && [ "$ticks" -lt 10 ]; do
                sleep 0.1
                ticks=$((ticks + 1))
            done
            kill -0 "$pid" 2>/dev/null && kill -9 "$pid" 2>/dev/null || true
            rc=124
            break
        fi
        sleep 0.1
        ticks=$((ticks + 1))
    done
    if [ "$rc" -eq 124 ]; then
        wait "$pid" 2>/dev/null || true
        bus_out="timed out after ${secs}s: $(cat "$tmp" 2>/dev/null || true)"  # swallow-ok: refusal detail only
    else
        wait "$pid" 2>/dev/null || rc=$?
        bus_out="$(cat "$tmp" 2>/dev/null || true)"  # swallow-ok: refusal detail only
    fi
    [ "$tmp" = /dev/null ] || rm -f "$tmp"
    return "$rc"
}

# bus_note <log> <text> -- a bus-chain step that worked, in the launch log.
bus_note() {
    printf '%s bus: %s\n' "$(date +%F_%T)" "$2" >> "$1"
}

# do_arm <session> <doc> <fill-signal> <log> [handoff] -- launch (or foreground-run,
# under CHIEF_ARM_FOREGROUND=1) the headed-arm target and print the armed
# lines. deadline_epoch/model/workdir are read from the outer resolution
# (constant for the whole invocation), not passed positionally.
do_arm() {
    local session="$1" doc="$2" fill_signal="$3" log="$4" handoff="${5:-}" arm
    # CONSOLE_ROLE is retired (its only working value was the
    # implicit default; a relay is a worker, armed via headed-arm-worker.sh --relay,
    # never through this chief path). A chief is what chief.sh arms, so
    # nothing is forwarded to headed-arm.sh's --role; a stale CONSOLE_ROLE in
    # the environment is ignored.
    mkdir -p "$(dirname "$log")"
    arm="${CHIEF_HEADED_ARM:-$HERE/../headed-arm.sh}"
    # This process itself may BE a worker (chief.sh next --arm run
    # from inside one) -- a worker's own profile/launcher env stays live in its
    # shell for its whole session (see chief_context_worker_env_unset_names),
    # and headed-arm.sh would otherwise resolve its ${HEADED_ARM_*:-default}
    # fallbacks and worker-profile vars from that leaked env. Scrub the whole
    # canonical set from THIS process's own environment before the launch
    # lines below run, so a fresh chief always arms clean regardless of
    # what launched the process running this script -- do_arm is always the
    # last thing its caller does (end of cmd_new / cmd_next, script exits
    # right after), so nothing downstream in this process needs them back.
    local -a leg_env_names=()
    local leg_env_name
    for leg_env_name in $(chief_context_worker_env_unset_names); do
        leg_env_names+=("$leg_env_name")
    done
    unset "${leg_env_names[@]}"
    # The chief's bus identity is registered here,
    # by its launcher, and bound by headed-arm.sh once it confirms the claude
    # pid. Whatever HIMMEL_BUS_* this process carries (a predecessor chief's
    # own HIMMEL_BUS_NAME is live in its shell) never reaches the successor, and
    # the chief profile's opt-in decides whether anything is registered.
    # A failed register refuses the launch, unless the bus is broken and the
    # launching shell set HIMMEL_LAUNCH_UNBOUND_OK=1 (never inherited by the
    # chief); a failed profile probe warns and the chief launches unbound.
    local bus_var bus_cli bus_args
    for bus_var in $(compgen -v HIMMEL_BUS_); do unset "$bus_var"; done
    unset HEADED_ARM_BUS HEADED_ARM_BUS_CLI HIMMEL_CHIEF_PREDECESSOR
    # A worker's launch exports its worktree here, and headed-arm.sh takes it as
    # the session's working directory; the chief always opens in this checkout.
    unset HEADED_ARM_REPO
    # The successor's workers tab into the window of the chief it succeeds
    # (headed-arm.sh tab_launch reads this); a fresh chain exports nothing.
    [ -z "$CHIEF_BUS_PREDECESSOR" ] || export HIMMEL_CHIEF_PREDECESSOR="$CHIEF_BUS_PREDECESSOR"
    bus_cli="${CHIEF_BUS_CLI:-$HERE/../../../marketplace/plugins/himmel-bus/bin/bus}"
    local bus_opt=0 bus_stamp=""
    console_bus_opted_in || bus_opt=$?
    if [ "$bus_opt" -eq 2 ]; then
        bus_warn "$log" "bus profile probe failed for $session - launching unbound: $bus_probe_out"
    elif [ "$bus_opt" -eq 0 ]; then
        bus_args=(register "$session" --role console)
        [ -n "$CHIEF_BUS_PREDECESSOR" ] && bus_args+=(--predecessor "$CHIEF_BUS_PREDECESSOR")
        if bus_bounded "$bus_cli" "${bus_args[@]}"; then
            export HIMMEL_BUS_NAME="$session" HEADED_ARM_BUS=1 HEADED_ARM_BUS_CLI="$bus_cli"
            # Still the outgoing chief here (identity is process ancestry):
            # stamp the successor so each worker's adopt passes while this one is live.
            if [ -n "$CHIEF_BUS_PREDECESSOR" ]; then
                if bus_out="$("$bus_cli" succeed "$session" 2>&1)"; then
                    bus_stamp=", stamped successor of $CHIEF_BUS_PREDECESSOR"
                else
                    bus_warn "$log" "bus succeed failed for $session - workers adopt only once $CHIEF_BUS_PREDECESSOR is gone: $bus_out"
                fi
            fi
            bus_note "$log" "registered $session as chief$bus_stamp"
        elif [ "${HIMMEL_LAUNCH_UNBOUND_OK:-}" = 1 ] && [ "$bus_captured" = 1 ] && [[ "$bus_out" != *"name already registered"* ]]; then
            # Operator override for a broken bus, set in the launching shell.
            # A held name is never overridden, nor is output that was lost.
            bus_warn "$log" "bus register failed for $session - launching unbound (HIMMEL_LAUNCH_UNBOUND_OK=1): $bus_out"
        else
            # An unbound chief can neither hear nor reach its
            # workers, so a failed register (a held name, whose error names the
            # cause and the way out, or a broken bus) refuses the launch.
            if [ "$bus_captured" != 1 ]; then
                bus_out="output lost (mktemp failed) - fix the temp dir and relaunch"
            elif [[ "$bus_out" != *"name already registered"* ]]; then
                bus_out="${bus_out:-no output} - the bus is broken: fix it, or set HIMMEL_LAUNCH_UNBOUND_OK=1 in the launching shell to launch unbound"
            fi
            bus_warn "$log" "bus register failed for $session - refusing to launch: $bus_out"
            return 2
        fi
    fi
    unset HIMMEL_LAUNCH_UNBOUND_OK
    # plugin /chief from any repo: a
    # foreign --project selects the bucket/prefix and is recorded in the
    # doc as data (see project_doc_value below) -- the chief session
    # itself ALWAYS opens in the himmel checkout, never HEADED_ARM_REPO'd
    # into the project. Himmel's own project-scoped hooks (the GO-file merge
    # gate, block-worker-askuserquestion) and the chief-kit's relative paths
    # only load there. Workers for the project are dispatched into it
    # explicitly with WORKER_SESSION_REPO=<project> (headed-arm-worker.sh), never by the
    # chief inheriting a repo override.
    if [ "$CONTEXT_GIVEN" -eq 1 ]; then
        export CHIEF_CONTEXT="$CHIEF_CONTEXT_RESOLVED_MODE"
    fi
    [ -z "$handoff" ] || fire_signal_when_ready "$handoff" "$fill_signal" "$SIGNAL_GRACE_SEC"
    if [ "${CHIEF_ARM_FOREGROUND:-0}" = "1" ]; then
        bash "$arm" --role chief "$session" "$doc" "$fill_signal" "$deadline_epoch" "$log" "$model"
    elif command -v setsid >/dev/null 2>&1; then
        setsid nohup bash "$arm" --role chief "$session" "$doc" "$fill_signal" "$deadline_epoch" "$log" "$model" >/dev/null 2>&1 &  # t13b-ok: one detached arm, bounded by its deadline epoch
    else
        nohup bash "$arm" --role chief "$session" "$doc" "$fill_signal" "$deadline_epoch" "$log" "$model" >/dev/null 2>&1 &  # t13b-ok: one detached arm, bounded by its deadline epoch
    fi
    echo "armed: name=$session doc=$doc signal=$fill_signal deadline=$deadline_epoch log=$log"
    echo "arm-log: $log"
}

fire_signal_when_ready() {
    # shellcheck disable=SC2016
    local w='h=$1 s=$2 end=$(( $(date +%s) + 10#$3 ))
while [ ! -e "$s" ] && [ "$(date +%s)" -lt "$end" ] && { grep -q "\`<[^\`]*>\`" "$h" 2>/dev/null; [ "$?" -ne 1 ]; }; do sleep 2; done
[ -e "$s" ] || : > "$s"'
    if command -v setsid >/dev/null 2>&1; then
        setsid nohup bash -c "$w" signal-fire "$1" "$2" "$3" </dev/null >/dev/null 2>&1 &  # t13b-ok: one detached watcher, bounded by its grace
    else
        nohup bash -c "$w" signal-fire "$1" "$2" "$3" </dev/null >/dev/null 2>&1 &  # t13b-ok: one detached watcher, bounded by its grace
    fi
    echo "signal-fire: $2 once the HANDOFF is filled, at the latest in ${3}s"
}

# The predecessor's wrap. A chief run inside its own session
# ($CLAUDE_CODE_SESSION_ID) writes WRAPPED and releases its lock only when
# live-subagents.sh proves it has no in-process subagent still running (a judge
# call whose verdict would otherwise die with the session); a live child, or no
# way to tell, refuses with exit 4 and writes nothing.
#
# Same for a non-harness process (a CI watcher, a suite run, a Monitor): the
# session's own wrap-subtree-check.sh must find none, or wrap refuses with exit 5
# naming each one. The chief's own chief-wait.sh waiter (and what it forked)
# is the one exemption: it is stopped here, and only after nothing else blocks.
wrap_subtree_gate() {
    local sub src=0 plan kills blocks pid subs sp cmd now
    sub=$(bash "${WRAP_SUBTREE_CHECK_BIN:-$HERE/../wrap-subtree-check.sh}" 2>&1) || src=$?
    [ "$src" -ne 0 ] || return 0
    if [ "$src" -ne 1 ]; then
        printf '%s\n' "$sub" >&2
        err "wrap refused: cannot prove this session has no live processes (above) - run it from the console's own session"
        exit 5
    fi
    plan=$(printf '%s\n' "$sub" | awk '
        /^  pid=/ { n++; for (i = 1; i <= NF; i++) { split($i, kv, "="); if (kv[1] == "pid") p = kv[2]; if (kv[1] == "ppid") q = kv[2] }
                    pid[n] = p; par[n] = q; row[n] = $0 }
        function wrapper(r) { return r ~ /cmd=[^ ]*(bash|zsh|sh) -c (source|\.) [^ ]*shell-snapshots\/snapshot-/ }
        END {
            for (a = 1; a <= n; a++) if (row[a] ~ /cmd=([^ ]*\/)?(bash|sh|zsh) ([^ ]*\/)?chief-wait\.sh( |$)/) { ex[pid[a]] = 1; w[pid[a]] = 1 }
            for (pass = 0; pass < 8; pass++) for (a = 1; a <= n; a++) {
                if (par[a] in ex) ex[pid[a]] = 1
                if (wrapper(row[a])) {
                    kids = 0; bad = 0
                    for (b = 1; b <= n; b++) if (par[b] == pid[a]) { kids++; if (!(pid[b] in ex)) bad++ }
                    if (kids > 0 && !bad) ex[pid[a]] = 1
                }
            }
            for (a = 1; a <= n; a++) if (pid[a] in w) dep[pid[a]] = 0
            for (pass = 0; pass < 8; pass++) for (a = 1; a <= n; a++) if ((par[a] in dep) && !(pid[a] in dep)) dep[pid[a]] = dep[par[a]] + 1
            for (a = 1; a <= n; a++) { if (pid[a] in w) print "KILL " pid[a]; else if (pid[a] in dep) { c = row[a]; sub(/^.*cmd=/, "", c); print "SUB " dep[pid[a]] " " pid[a] " " c } else if (!(pid[a] in ex)) print "BLOCK " row[a] }
        }')
    blocks=$(printf '%s\n' "$plan" | sed -n 's/^BLOCK //p')
    kills=$(printf '%s\n' "$plan" | sed -n 's/^KILL //p')
    subs=$(printf '%s\n' "$plan" | sed -n 's/^SUB //p' | sort -rn)
    if [ -n "$blocks" ] || [ -z "$kills" ]; then
        printf '%s\n' "$sub" >&2
        err "wrap refused: this session has live non-harness processes (above) - stop them or let them finish, then re-run"
        exit 5
    fi
    for pid in $kills; do
        # a recycled pid must not be TERMed: only a live chief-wait.sh process is
        if { ps -ww -o args= -p "$pid" 2>/dev/null || ps -o args= -p "$pid" 2>/dev/null; } | grep -Eq '^([^ ]*/)?(bash|sh|zsh) ([^ ]*/)?chief-wait\.sh( |$)'; then
            # its whole subtree first, deepest-first, each pid confirmed gone, so
            # no descendant outlives it as an orphan the re-check below can no
            # longer see
            while read -r _ sp cmd; do
                # a gone pid is skipped; a live one whose argv no longer matches its
                # snapshot row (reused pid, or an exec) is never signalled, and the
                # wrap is refused with the waiter left running
                now=$(ps -ww -o args= -p "$sp" 2>/dev/null || ps -o args= -p "$sp" 2>/dev/null) || now=""
                [ -n "$now" ] || continue
                # an empty snapshot cmd would match any live process at that pid
                case "$now" in "$cmd"*) [ -n "$cmd" ] || { err "wrap refused: descendant $sp of the chief-wait waiter has no recorded command - waiter left running, re-run"; exit 5; } ;; *)
                    err "wrap refused: descendant $sp of the chief-wait waiter changed since the check (now: $now) - waiter left running, re-run"
                    exit 5 ;;
                esac
                kill -TERM "$sp" 2>/dev/null || true
                for _ in 1 2 3 4 5 6 7 8 9 10; do kill -0 "$sp" 2>/dev/null || break; sleep 0.2; done
                if kill -0 "$sp" 2>/dev/null; then
                    kill -KILL "$sp" 2>/dev/null || true
                    sleep 0.2
                fi
                if kill -0 "$sp" 2>/dev/null; then
                    err "wrap refused: descendant $sp of the chief-wait waiter survived TERM and KILL - waiter left running, re-run once it exits"
                    exit 5
                fi
            done <<EOS
$subs
EOS
            kill -TERM "$pid" 2>/dev/null || true
        fi
    done
    for _ in 1 2 3 4 5 6 7 8 9 10; do
        src=0; sub=$(bash "${WRAP_SUBTREE_CHECK_BIN:-$HERE/../wrap-subtree-check.sh}" 2>&1) || src=$?
        [ "$src" -ne 0 ] || return 0
        sleep 0.5
    done
    printf '%s\n' "$sub" >&2
    err "wrap refused: processes are still alive after stopping the chief-wait waiter (above) - re-run once they exit"
    exit 5
}

check_handoff_items_owed() {
    local unowed known check_ids=1
    [ -e "$1" ] || [ -L "$1" ] || return 0
    [ -f "$1" ] && [ -r "$1" ] || { err "refusing to hand over: cannot read $1"; return 1; }
    if known="$(bash "$HERE/../chief-kit/owe.sh" list --bucket "$2" --all)"; then
        known="$(printf '%s\n' "$known" | cut -f1 | tr '\n' ' ')"
    else
        check_ids=0
        err "warning: the owed ledger $2/owed.jsonl is unreadable: a HANDOFF item's o<N> is not checked against it"
    fi
    unowed="$(KNOWN=" $known " CHECK_IDS="$check_ids" awk '
        function covered(s,   t, id) {
            t = tolower(s)
            if (t ~ /\(closed\)[ \t.]*$/) return 1
            while (match(t, /(^|[^a-z0-9_])o[1-9][0-9]*([^a-z0-9_]|$)/)) {
                id = substr(t, RSTART, RLENGTH); gsub(/[^o0-9]/, "", id)
                if (ENVIRON["CHECK_IDS"] != 1 || index(ENVIRON["KNOWN"], " " id " ")) return 1
                t = substr(t, RSTART + RLENGTH - 1)
            }
            return 0
        }
        function flush() { if (num != "" && !covered(item)) printf "  item %s: %s\n", num, substr(first, 1, 160); num = "" }
        /^[ \t]*(\*\*)?[0-9]+[.):](\*\*)?[ \t]/ { flush(); match($0, /^[ \t]*/); ind = RLENGTH; first = $0; sub(/^[ \t]*(\*\*)?/, "", first); num = first; sub(/[^0-9].*/, "", num); sub(/^[0-9]+[.):](\*\*)?[ \t]+/, "", first); item = first; next }
        /^[ \t]*$/ || /^#/ { flush(); next }
        /^[ \t]*[-*+][ \t]/ { match($0, /^[ \t]*/); if (RLENGTH <= ind) { flush(); next } }
        num != "" { item = item " " $0 }
        END { flush() }' "$1")" || { err "refusing to hand over: cannot read $1"; return 1; }
    [ -n "$unowed" ] || return 0
    err "refusing to hand over: a numbered item of $1 carries no (closed) mark and no owed-row id (o<N>) that $2/owed.jsonl holds:"
    printf '%s\n' "$unowed" >&2
    err "  write a row for each, put the o<N> it prints in the item (or mark it (closed)), and retry: bash $HERE/../chief-kit/owe.sh add --bucket $2 --chief <letter> --kind ticket|proof|ruling|step --text \"<the item>\""
    return 1
}

cmd_wrap() {
    if [ "$#" -lt 2 ] || [ "$#" -gt 3 ]; then
        echo "usage: chief.sh wrap <chief-doc> <release-token> [<text>]" >&2
        exit 1
    fi
    local doc="$1" token="$2" text="${3:-handed over}" out rc=0
    out=$(bash "${LIVE_SUBAGENTS_BIN:-$HERE/../chief-kit/live-subagents.sh}" 2>&1) || rc=$?
    if [ "$rc" -ne 0 ]; then
        printf '%s\n' "$out" >&2
        if [ "$rc" -eq 1 ]; then
            err "wrap refused: this session has live subagents (above) - wait for their results, then re-run"
        else
            err "wrap refused: cannot prove this session has no live subagents (above) - run it from the console's own session"
        fi
        exit 4
    fi
    check_handoff_items_owed "${doc%.md}-HANDOFF.md" "$(dirname "$doc")" || exit 11
    # prove the token first (heartbeat refuses a wrong one and changes nothing),
    # so neither a wrong token nor a failed append leaves a half-done wrap, and
    # the gate below never stops the waiter for a wrap that will be refused
    bash "$HERE/../queue-lock.sh" heartbeat "$doc" "$token" >/dev/null || exit 1
    wrap_subtree_gate
    bash "$HERE/../chief-kit/append-results.sh" "$doc" "WRAPPED — $text" || exit 1
    bash "$HERE/../queue-lock.sh" release "$doc" "$token" || exit 1
}

# The HANDOFF's open-judge-calls fact: this session's running
# subagents when `next` runs. Fails open to a note, like handoff-facts.sh.
judge_calls_now() {
    local out rc=0
    out=$(bash "$HERE/../chief-kit/live-subagents.sh" 2>&1) || rc=$?
    case "$rc" in
        0) echo "none running" ;;
        1) printf '%s\n' "$out" | sed -n 's/^LIVE-SUBAGENT /- /p' ;;
        *) echo "unavailable ($(printf '%s\n' "$out" | head -n 1))" ;;
    esac
}

verdict_written_since_dispatch() {
    local qid_dir="$1" dispatch_meta="$2" f
    for f in "$qid_dir"/*.md; do
        [ -f "$f" ] && ! [ "$dispatch_meta" -nt "$f" ] && return 0
    done
    return 1
}

judges_owed_now() {
    local sid="${CLAUDE_CODE_SESSION_ID:-}" projects="${CLAUDE_CONFIG_DIR:-$HOME/.claude}/projects"
    local vdir meta fields atype desc aid qid n=0 parent=""
    case "$sid" in
        [0-9a-f][0-9a-f][0-9a-f][0-9a-f][0-9a-f][0-9a-f][0-9a-f][0-9a-f]-[0-9a-f][0-9a-f][0-9a-f][0-9a-f]-[0-9a-f][0-9a-f][0-9a-f][0-9a-f]-[0-9a-f][0-9a-f][0-9a-f][0-9a-f]-[0-9a-f][0-9a-f][0-9a-f][0-9a-f][0-9a-f][0-9a-f][0-9a-f][0-9a-f][0-9a-f][0-9a-f][0-9a-f][0-9a-f]) ;;
        *) echo "JUDGE-OWED: unavailable (no session id)"; return 0 ;;
    esac
    for meta in "$projects"/*/"$sid".jsonl; do
        [ -f "$meta" ] || continue
        [ -z "$parent" ] || { echo "JUDGE-OWED: unavailable (more than one transcript for session $sid)"; return 0; }
        parent="$meta"
    done
    [ -n "$parent" ] || { echo "JUDGE-OWED: unavailable (no transcript for session $sid under $projects)"; return 0; }
    vdir="$(. "$HERE/../../lib/go-gate.sh" && r="$(go_resolve_root "$repo")" && s="$(go_verdict_scope "$repo")" && printf '%s/%s/verdicts' "$r" "$s")" \
        || { echo "JUDGE-OWED: unavailable (cannot resolve the verdicts directory for $repo)"; return 0; }
    for meta in "${parent%.jsonl}"/subagents/agent-*.meta.json; do
        [ -f "$meta" ] || continue
        # swallow-ok: a failed read prints the unavailable line below, never a value
        fields="$(jq -r '[.agentType // "", .description // ""] | @tsv' "$meta" 2>/dev/null)" \
            || { echo "JUDGE-OWED: unavailable (unreadable registry entry $meta)"; return 0; }
        IFS="$(printf '\t')" read -r atype desc <<EOF_META
$fields
EOF_META
        [ "$atype" = judge-ro ] || continue
        aid="$(basename "$meta" .meta.json)"; aid="${aid#agent-}"
        qid="$(printf '%s\n' "$desc" | sed -n 's/^Judge \([A-Za-z0-9][A-Za-z0-9._-]*\) on [A-Z][A-Z0-9]*-[0-9][0-9]*$/\1/p')"
        if [ -z "$qid" ]; then
            printf 'JUDGE-OWED unknown (%s: %s) — brief: %s\n' "$aid" "$desc" "${meta%.meta.json}.jsonl"
            n=$((n + 1))
            continue
        fi
        verdict_written_since_dispatch "$vdir/$qid" "$meta" && continue
        printf 'JUDGE-OWED %s — %s — brief: %s\n' "$qid" "$desc" "${meta%.meta.json}.jsonl"
        n=$((n + 1))
    done
    [ "$n" -gt 0 ] || echo "JUDGE-OWED: none"
}

repoint_resume_rows() {
    local m="$1" doc sib cur docs moved=""
    cur="$(cat "$m")" || return 0
    docs="$(jq -r "$JQ_W"'W[]? | objects | .doc // empty' "$m" 2>/dev/null)" || return 0  # swallow-ok: an unreadable manifest has no row to re-point; the copy stays as it was
    while IFS= read -r doc; do
        case "$doc" in *-RESUME.md) ;; *) continue ;; esac
        sib="${doc%-RESUME.md}.md"
        [ -f "$doc" ] && [ -f "$sib" ] && [ "$sib" -nt "$doc" ] || continue
        [ -z "$(worker_tail_status "$doc")" ] && [ -n "$(worker_tail_status "$sib")" ] || continue
        cur="$(printf '%s\n' "$cur" | jq --arg d "$doc" --arg s "$sib" --arg l "$(worker_label "$sib")" \
            '(if has("workers") then "workers" else "legs" end) as $k
             | .[$k] |= map(if (type == "object") and .doc == $d then .doc = $s | .label = $l else . end)')" \
            || { err "warning: could not re-point $doc to $sib in $m"; return 0; }
        moved=1
    done <<EOF
$docs
EOF
    [ -n "$moved" ] || return 0
    { printf '%s\n' "$cur" > "$m.tmp" && mv -f "$m.tmp" "$m"; } || err "warning: could not rewrite $m"
}

# The HANDOFF's "Wrapped with open PR" section: every fleet-manifest worker
# whose last marker is WRAPPED and whose doc still names a PR that is open, so
# the successor cannot drop it when the carry-forward is hand-written prose.
wrapped_open_prs_section() { # <predecessor doc>
    local doc="$1" manifest="${1%.md}.fleet.json" facts="$HERE/../chief-kit/handoff-facts.sh"
    local open rows label ldoc n found=0 mtime lookup_failed=""
    printf '## Wrapped with open PR\n\n'
    printf 'The successor dispositions each entry below (relaunch, GO or close) BEFORE its first dispatch.\n\n'
    open="$(bash "$facts" prs "$doc" --repo "$repo" 2>/dev/null | sed -n 's/^#\([0-9][0-9]*\) .*/\1/p')" || { open=""; lookup_failed=1; }
    if [ -f "$manifest" ] && [ -n "$open" ] && rows="$(jq -r "$JQ_W"'W[] | "\(.label)\t\(.doc)"' "$manifest" 2>/dev/null)"; then
        while IFS="$(printf '\t')" read -r label ldoc; do
            [ -f "$ldoc" ] || continue
            [ "$(worker_tail_status "$ldoc")" = WRAPPED ] || continue
            # shellcheck disable=SC2013 # the words are bare digits
            for n in $(grep -oE '(READY|PR|#)[ #]*[0-9]+' "$ldoc" | grep -oE '[0-9]+$' | sort -u); do
                printf '%s\n' "$open" | grep -qx "$n" || continue
                mtime="$(date -r "$ldoc" '+%Y-%m-%d %H:%M' 2>/dev/null)" || mtime="unknown"
                printf -- '- PR #%s (%s), orphan since %s: %s\n' "$n" "$label" "$mtime" "$ldoc"
                found=1
            done
        done <<EOF_ROWS
$rows
EOF_ROWS
    fi
    if [ -n "$lookup_failed" ]; then
        printf 'unknown — the open-PR lookup failed, so check the open PRs against the WRAPPED workers by hand.\n'
    elif [ "$found" -ne 1 ]; then
        printf 'none — no WRAPPED worker in the fleet manifest names a PR that is still open.\n'
    fi
}

cmd_overflow() {
    local doc dir files
    { [ "${1:-}" = --doc ] && [ -n "${2:-}" ]; } || { echo "usage: chief.sh overflow --doc <chief doc>" >&2; exit 1; }
    doc="$2"
    [ -f "$doc" ] || { echo "console: no chief doc $doc" >&2; exit 1; }
    dir="$(dirname "$doc")"
    files="$(ls -1t "$dir"/specs/decisions/chief-history-*.md "$dir"/specs/history/chief-live-state-*.md 2>/dev/null || :)"  # swallow-ok: no history file lists nothing
    [ -n "$files" ] || { echo "no queue segments were shortened, moved or pruned beside $doc"; return 0; }
    # shellcheck disable=SC2016
    printf '%s\n' "$files" | tr '\n' '\0' | xargs -0 awk '
        FNR == 1 { on = 0 }
        /^#+ / { on = ($0 ~ /^## queue: / || $0 ~ /^# Live state pruned by queue-prune\.sh/); if (on) { print ""; print $0; print "(" FILENAME ")" } next }
        on && NF && !seen[$0]++ { print }'
}

CMD="${1:-}"
case "$CMD" in
    -h|--help) usage; exit 0 ;;
    wrap) shift; cmd_wrap "$@"; exit 0 ;;
    overflow) shift; cmd_overflow "$@"; exit 0 ;;
    new|next) shift ;;
    "") usage >&2; exit 1 ;;
    *) err "unknown command: $CMD"; usage >&2; exit 1 ;;
esac

NAME="chief"
NAME_GIVEN=0
ARM=0
RELAY_ON_LIVE=1
DRY_RUN=0
MODEL=""
CONTEXT=""
CONTEXT_GIVEN=0
BUCKET=""
PREFIX=""
PROJECT_ARG=""
DEADLINE_MIN=480
DOC_ARG=""
DATE_ARG=""
REASON=""
DATE_GIVEN=0

while [ "$#" -gt 0 ]; do
    case "$1" in
        --name)
            [ "$#" -ge 2 ] || { usage >&2; exit 1; }
            NAME="$2"; NAME_GIVEN=1; shift 2 ;;
        --name=*)
            NAME="${1#--name=}"; NAME_GIVEN=1; shift ;;
        --doc)
            [ "$CMD" = next ] || { err "--doc is only valid for 'next'"; usage >&2; exit 1; }
            [ "$#" -ge 2 ] || { usage >&2; exit 1; }
            DOC_ARG="$2"; shift 2 ;;
        --doc=*)
            [ "$CMD" = next ] || { err "--doc is only valid for 'next'"; usage >&2; exit 1; }
            DOC_ARG="${1#--doc=}"; shift ;;
        --date)
            [ "$CMD" = next ] || { err "--date is only valid for 'next'"; usage >&2; exit 1; }
            [ "$#" -ge 2 ] || { usage >&2; exit 1; }
            DATE_ARG="$2"; DATE_GIVEN=1; shift 2 ;;
        --date=*)
            [ "$CMD" = next ] || { err "--date is only valid for 'next'"; usage >&2; exit 1; }
            DATE_ARG="${1#--date=}"; DATE_GIVEN=1; shift ;;
        --reason)
            [ "$CMD" = next ] || { err "--reason is only valid for 'next'"; usage >&2; exit 1; }
            [ "$#" -ge 2 ] || { usage >&2; exit 1; }
            REASON="$2"; shift 2 ;;
        --arm) ARM=1; shift ;;
        --relay-on-live)
            [ "$CMD" = next ] || { err "--relay-on-live is only valid for 'next'"; usage >&2; exit 1; }
            RELAY_ON_LIVE=1; shift ;;
        --no-relay-on-live)
            [ "$CMD" = next ] || { err "--no-relay-on-live is only valid for 'next'"; usage >&2; exit 1; }
            RELAY_ON_LIVE=0; shift ;;
        --dry-run) DRY_RUN=1; shift ;;
        --model) [ "$#" -ge 2 ] || { usage >&2; exit 1; }; MODEL="$2"; shift 2 ;;
        --model=*) MODEL="${1#--model=}"; shift ;;
        --context)
            if [ "$#" -lt 2 ] || ! chief_context_valid "$2"; then
                err "--context must be 1m or standard"; exit 2
            fi
            CONTEXT="$2"; CONTEXT_GIVEN=1; shift 2 ;;
        --context=*)
            CONTEXT="${1#--context=}"
            chief_context_valid "$CONTEXT" || { err "--context must be 1m or standard"; exit 2; }
            CONTEXT_GIVEN=1; shift ;;
        --bucket) [ "$#" -ge 2 ] || { usage >&2; exit 1; }; BUCKET="$2"; shift 2 ;;
        --bucket=*) BUCKET="${1#--bucket=}"; shift ;;
        --prefix) [ "$#" -ge 2 ] || { usage >&2; exit 1; }; PREFIX="$2"; shift 2 ;;
        --prefix=*) PREFIX="${1#--prefix=}"; shift ;;
        --project) [ "$#" -ge 2 ] || { usage >&2; exit 1; }; PROJECT_ARG="$2"; shift 2 ;;
        --project=*) PROJECT_ARG="${1#--project=}"; shift ;;
        --deadline-min) [ "$#" -ge 2 ] || { usage >&2; exit 1; }; DEADLINE_MIN="$2"; shift 2 ;;
        --deadline-min=*) DEADLINE_MIN="${1#--deadline-min=}"; shift ;;
        -h|--help) usage; exit 0 ;;
        *) err "unknown arg: $1"; usage >&2; exit 1 ;;
    esac
done

case "$DEADLINE_MIN" in
    ''|*[!0-9]*) err "--deadline-min must be a positive integer, got '$DEADLINE_MIN'"; exit 1 ;;
esac
SIGNAL_GRACE_SEC="${CHIEF_SIGNAL_GRACE_SEC:-300}"
case "$SIGNAL_GRACE_SEC" in
    ''|*[!0-9]*) err "CHIEF_SIGNAL_GRACE_SEC must be a whole number of seconds, got '$SIGNAL_GRACE_SEC'"; exit 1 ;;
esac

# --- resolve root / slug / repo (moved ahead of the project-inheritance
# block below): the cross-bucket auto-discovery block that
# follows needs root/slug to search with, and nothing between here and the
# old position depended on the previous ordering.
if ! root="$(handover_root)"; then
    err "set HANDOVER_DIR or run /handover-setup."
    exit 2
fi
# #1410: resolve from this script's OWN checkout, like load_dotenv above --
# user_slug's forge/git-config fallbacks read the cwd, and the plugin chief
# runs from any directory, so a foreign cwd forked the chain into another slug.
# The subshell also scrubs GIT_DIR & co (git-clean.sh): an inherited one would
# void the cd, git answering about ITS repo instead.
if ! slug="$(cd "$HERE/../../.." && git_env_scrub && user_slug)"; then
    err "cannot resolve USER_SLUG. Set USER_SLUG or configure your forge login / git user.name."
    exit 2
fi
repo="$(resolve_repo)"

# A bare `next` with nothing pinning down where to search (no
# --doc, no $CHIEF_DOC, no --bucket/$CHIEF_BUCKET/--prefix/--project)
# cannot resolve state_dir before searching for a predecessor -- state_dir
# derives from bucket, which derives from the project this block is trying
# to discover in the first place. Widen the search across every bucket this
# operator has ever used, rank candidates by the same date+letter key
# resolve_predecessor's own cross-date branch uses below (never a raw name
# sort -- AA sorts before B lexically despite being the later letter), and
# hand the winner to DOC_ARG so the EXISTING --doc-given machinery (the
# project-inheritance block right after this one, the --name-from-doc
# inference further down, resolve_predecessor itself) does the rest
# unmodified -- including refusing a poisoned recorded project exactly as
# --project would. Any of --doc/$CHIEF_DOC/--bucket/
# $CHIEF_BUCKET/--prefix/--project pins the search on its own and skips
# this block entirely, so explicit flags always still win.
if [ "$CMD" = next ] && [ -z "$PROJECT_ARG" ] && [ -z "$DOC_ARG" ] && [ -z "${CHIEF_DOC:-}" ] && [ -z "$BUCKET" ] && [ -z "${CHIEF_BUCKET:-}" ] && [ -z "$PREFIX" ]; then
    _auto_name="$(chief_name "$(slugify "$NAME")")"
    _auto_old="$(console_name "$_auto_name")"
    if [ -n "$_auto_name" ]; then
        _auto_newest="" _auto_newest_key=""
        for _auto_cand in "$root/$slug/"*/*"-nextleg-"*"-${_auto_name}.md" "$root/$slug/"*/*"-nextleg-"*"-${_auto_old}.md"; do
            [ -f "$_auto_cand" ] || continue
            _auto_base="${_auto_cand##*/}"
            _auto_stem="${_auto_base%.md}"
            _auto_prefix_part="${_auto_stem%-"$_auto_name"}"
            [ "$_auto_prefix_part" = "$_auto_stem" ] && _auto_prefix_part="${_auto_stem%-"$_auto_old"}"
            [ "$_auto_prefix_part" = "$_auto_stem" ] && continue
            if [[ "$_auto_prefix_part" =~ ^[A-Z0-9]+-nextleg-([0-9]{4}-[0-9]{2}-[0-9]{2})([A-Z]{1,2})$ ]]; then
                _auto_cdate="${BASH_REMATCH[1]}"
                _auto_cletter="${BASH_REMATCH[2]}"
            else
                continue
            fi
            letter_key "$_auto_cdate" "$_auto_cletter"; _auto_key="$REPLY"
            if [ -z "$_auto_newest_key" ] || [[ "$_auto_key" > "$_auto_newest_key" ]]; then
                _auto_newest_key="$_auto_key"
                _auto_newest="$_auto_cand"
            fi
        done
        # A newer nextleg doc of ANOTHER name (the live chain is roadmap-chief, the
        # default name matches only a weeks-old bare -console doc) means the default
        # name is the wrong chain: refuse and list, never take the old doc.
        if [ "$NAME_GIVEN" -ne 1 ]; then
            _auto_newer=""
            for _auto_cand in "$root/$slug/"*/*"-nextleg-"*.md; do
                [ -f "$_auto_cand" ] || continue
                _auto_stem="${_auto_cand##*/}"; _auto_stem="${_auto_stem%.md}"
                case "$_auto_stem" in *HANDOFF*|*LINEAGE*) continue ;; esac
                if [[ "$_auto_stem" =~ ^[A-Z0-9]+-nextleg-([0-9]{4}-[0-9]{2}-[0-9]{2})([A-Z]{1,2})-.+$ ]]; then
                    letter_key "${BASH_REMATCH[1]}" "${BASH_REMATCH[2]}"; _auto_key="$REPLY"
                else
                    continue
                fi
                if [ -z "$_auto_newest_key" ] || [[ "$_auto_key" > "$_auto_newest_key" ]]; then
                    _auto_newer="${_auto_newer}${_auto_key} ${_auto_cand}"$'\n'
                fi
            done
            if [ -n "$_auto_newer" ]; then
                err "the newest nextleg doc under $root/$slug is not named '$_auto_name' (or '$_auto_old'), so a bare next would take an older chain; pass --name or --doc. Newer candidates:"
                printf '%s' "$_auto_newer" | sort -r | head -n 5 | sed 's/^[^ ]* /  /' >&2
                exit 1
            fi
        fi
        [ -n "$_auto_newest" ] && DOC_ARG="$_auto_newest"
        unset _auto_cand _auto_base _auto_stem _auto_prefix_part _auto_cdate _auto_cletter _auto_key _auto_newest _auto_newest_key _auto_newer
    fi
    unset _auto_name _auto_old
fi

# A `next` with no explicit
# --project must not silently record the successor as running "in the
# himmel checkout itself" for a chain that is FOR a foreign project -- the
# chief session always lives in $REPO by design, so the plugin /chief
# wrapper never derives --project from cwd for `next` (only for `new`), and
# without one this defaults PROJECT_ARG from the predecessor doc's own
# recorded project line, feeding the SAME bucket/prefix/registry resolution
# below as an explicit --project would. Possible either when the predecessor
# doc is known up front (--doc / $CHIEF_DOC) or once the auto-discovery
# block above has populated DOC_ARG; an explicit --project always still wins.
if [ "$CMD" = next ] && [ -z "$PROJECT_ARG" ]; then
    _predecessor_doc_early="${DOC_ARG:-${CHIEF_DOC:-}}"
    if [ -n "$_predecessor_doc_early" ] && [ -f "$_predecessor_doc_early" ]; then
        # shellcheck disable=SC2016  # single-quoted sed pattern; no expansion wanted
        _predecessor_project_early="$(sed -n 's/.*The project this console is FOR is \*\*`\([^`]*\)`\*\*.*/\1/p' "$_predecessor_doc_early" | head -n1)"
        case "$_predecessor_project_early" in
            ''|none*) _predecessor_project_early="" ;;
        esac
        # A recorded project that is not an absolute, existing directory is
        # refused exactly as --project would refuse it: dropping it would silently turn a foreign chain into a himmel
        # one. A relative value is refused too -- it would resolve against
        # whatever cwd this run happens to have.
        if [ -n "$_predecessor_project_early" ]; then
            case "$_predecessor_project_early" in
                /*) [ -d "$_predecessor_project_early" ] || _predecessor_project_bad=1 ;;
                *) _predecessor_project_bad=1 ;;
            esac
            if [ -n "${_predecessor_project_bad:-}" ]; then
                err "--project must be an existing directory, got '$_predecessor_project_early'"
                err "(recorded as the project in the predecessor doc $_predecessor_doc_early)"
                exit 1
            fi
            PROJECT_ARG="$_predecessor_project_early"
        fi
    fi
    unset _predecessor_doc_early _predecessor_project_early
fi
# plugin /chief from any repo -- himmel's own JIRA_PROJECT_KEY and repo
# aren't the project's. --project marks the session as being FOR a DIFFERENT
# checkout than this one: when it resolves to somewhere other than $repo,
# bucket/prefix below derive from the PROJECT instead of from himmel, and the
# project is recorded as data in the chief doc (see project_doc_value) --
# the chief session itself always stays in $repo (do_arm above never
# retargets it). Canonicalized with `pwd -P`: a symlink to himmel, or two spellings of the SAME real repo (a
# trailing slash, a relative path), still compare equal and count as "not
# foreign".
project_dir=""
if [ -n "$PROJECT_ARG" ]; then
    [ -d "$PROJECT_ARG" ] || { err "--project must be an existing directory, got '$PROJECT_ARG'"; exit 1; }
    project_canon="$(cd "$PROJECT_ARG" && pwd -P)"
    if [ "$project_canon" != "$repo" ]; then
        project_dir="$project_canon"
    fi
fi
# A foreign project folder that would not load the himmel guard hooks is refused (exit 18) before the
# registry match, any chief doc or registry write, do_arm or terminal call: every worker this chief
# launched there would be refused anyway. UNGUARDED_LAUNCH_OK=1 (launching shell) starts it with one WARN.
# The chief has no session name yet, so the message names the project folder's basename.
if [ -n "$project_dir" ]; then
    _lg_rc=0; _lg_reason="$(bash "$HERE/../../lib/launch-guard-check.sh" "$project_dir")" || _lg_rc=$?
    if [ "$_lg_rc" -ne 0 ]; then
        case "$_lg_rc" in
            1) ;;
            2) _lg_reason="folder cannot be resolved" ;;
            *) _lg_reason="launch-guard-check failed (rc $_lg_rc)" ;;
        esac
        _lg_name="$(basename "$project_dir")"
        _lg_phys="$(cd -P -- "$project_dir" 2>/dev/null && pwd -P)" || _lg_phys="$project_dir"  # swallow-ok: an unresolvable folder is named raw in the message
        if [ "${UNGUARDED_LAUNCH_OK:-}" = "1" ]; then
            echo "WARN unguarded launch of $_lg_name in $_lg_phys ($_lg_reason; UNGUARDED_LAUNCH_OK=1)" >&2
        else
            echo "chief: refusing to launch $_lg_name: $_lg_phys does not load the himmel guard hooks ($_lg_reason). Launch from a himmel checkout or worktree, register the repo and wire the user guard layer (himmelctl ensure), or set UNGUARDED_LAUNCH_OK=1 in the launching shell to launch it unguarded." >&2
            exit 18
        fi
    fi
fi
project_doc_value="none — this console runs in the himmel checkout itself"
[ -n "$project_dir" ] && project_doc_value="$project_dir"

# registry_lookup_for_project <project_dir> -- prints "<key>\t<jira_project>" and returns 0 on a match: an exact
# registered path, or the project's slugified basename against one of a
# registry key's ALIASES (curated, so no path check needed). 1 on no match,
# 2 on an unreadable registry. Refuses instead (exit 1, caller exits 1) when
# the basename-derived slug merely equals an existing key's NAME but that
# key's own path differs -- a bare name coincidence is not confirmation the
# two are the same repo, and silently mixing two unrelated projects into one
# bucket/prefix chain (P4) is worse than a loud refusal to disambiguate.
registry_lookup_for_project() {
    local dir="$1" reg rr_canon bn_slug out rc
    reg="${HANDOVER_REGISTRY:-$HOME/.claude/handover/registry.json}"
    [ -f "$reg" ] || return 1
    # shellcheck disable=SC1003  # '\\' is a literal backslash for tr, not a quote escape
    rr_canon="$(printf '%s' "$dir" | tr '\\' '/' | sed 's:/*$::' | tr '[:upper:]' '[:lower:]')"
    bn_slug="$(slugify "$(basename "$dir")")"
    out="$(REG="$reg" RR="$rr_canon" BN="$bn_slug" node -e '
        const fs = require("fs"), e = process.env;
        let j;
        try { j = JSON.parse(fs.readFileSync(e.REG, "utf8")); } catch (err) { process.exit(2); }
        const repos = (j && j.repos) || {};
        const norm = p => String(p || "").replace(/\\/g, "/").replace(/\/+$/, "").toLowerCase();
        for (const k of Object.keys(repos)) {
            if (norm(repos[k].path) === e.RR) {
                process.stdout.write([k, repos[k].jira_project || ""].join("\t"));
                process.exit(0);
            }
        }
        // A key-NAME or ALIAS match (no path confirmation) is only a
        // coincidence unless it is the registered projects own path too --
        // checked above and already returned. Treat it as a collision, not a
        // match: an unrelated project sharing a basename (a repo named
        // himmel, internal or docs at another path) must not silently inherit
        // another projects bucket/prefix.
        const display = p => String(p || "").replace(/\\/g, "/").replace(/\/+$/, "");
        for (const k of Object.keys(repos)) {
            const aliases = (repos[k].aliases || []).map(a => String(a).toLowerCase());
            if (k.toLowerCase() === e.BN || aliases.includes(e.BN)) {
                process.stdout.write([k, display(repos[k].path)].join("\t"));
                process.exit(3);
            }
        }
        process.exit(1);
    ')"
    rc=$?
    printf '%s' "$out"
    return "$rc"
}
# The lookup above runs inside a `$( )` command substitution, so an `exit`
# there would only kill that subshell, not the script -- a collision (rc 3)
# would silently fall through to the "not registered" warning below instead
# of refusing. So all exit-bearing decisions on its result happen HERE, in
# the real script scope.
project_registry_key=""
project_registry_jira=""
if [ -n "$project_dir" ]; then
    # `if x=$(...); then` is the errexit-safe form under `set -e` -- a plain
    # `x=$(...); rc=$?` assignment would abort the script on a non-zero
    # substitution (the collision/unreadable cases) before `rc=$?` ever runs.
    if _reg_match="$(registry_lookup_for_project "$project_dir")"; then
        _reg_rc=0
    else
        _reg_rc=$?
    fi
    case "$_reg_rc" in
        0)
            project_registry_key="${_reg_match%%$'\t'*}"
            project_registry_jira="${_reg_match#*$'\t'}"
            ;;
        2)
            err "handover registry unreadable (${HANDOVER_REGISTRY:-$HOME/.claude/handover/registry.json})"
            exit 2
            ;;
        3)
            # An explicit --bucket already disambiguates the collision the
            # message below is warning about -- refusing anyway would make
            # the documented remedy unusable.
            if [ -z "$BUCKET" ]; then
                err "resolved bucket '$(slugify "$(basename "$project_dir")")' for --project '$project_dir' collides with the registered project at '${_reg_match#*$'\t'}' — pass --bucket to disambiguate, or register this path: /handover register"
                exit 1
            fi
            ;;
        *)
            err "'$project_dir' is not in the handover registry — using its basename for bucket/prefix. Register it for stable naming: /handover register"
            ;;
    esac
fi

# bucket: --bucket, else $CHIEF_BUCKET, else the registry key for a
# registered foreign --project, else basename of a foreign --project, else
# derived from the repo basename — every branch already goes through
# `slugify` uniformly, so no ONE source can bypass sanitization the others
# get (the class of bug a --prefix flag branch alone would leave open). The only gap
# slugify itself doesn't close is a source that slugifies to nothing (e.g.
# CHIEF_BUCKET='###') — refused once, after precedence settles, same
# principle as prefix below.
if [ -n "$BUCKET" ]; then
    bucket="$(slugify "$BUCKET")"
elif [ -n "${CHIEF_BUCKET:-}" ]; then
    bucket="$(slugify "$CHIEF_BUCKET")"
elif [ -n "$project_registry_key" ]; then
    bucket="$(slugify "$project_registry_key")"
elif [ -n "$project_dir" ]; then
    bucket="$(slugify "$(basename "$project_dir")")"
else
    bucket="$(slugify "$(basename "$repo")")"
fi
if [ -z "$bucket" ]; then
    err "resolved --bucket is empty after slugifying — pass an explicit --bucket with at least one alphanumeric character"
    exit 1
fi
# prefix: --prefix, else the registry's jira_project for a registered foreign
# --project, else $JIRA_PROJECT_KEY (only when NOT a foreign --project --
# himmel's own key doesn't belong to another project), else derived from
# bucket. Validated ONCE here, on the RESOLVED value, after precedence
# settles — not per-branch — so no source (flag, env, or a future derivation
# change) can bypass it. Validating only the --prefix flag branch would leave
# JIRA_PROJECT_KEY reaching the same path construction unvalidated. Unlike --name/--bucket (slugified),
# a malformed prefix is refused rather than silently rewritten: a Jira-style
# project key is uppercase alphanumerics, and '../OTHER' copied verbatim
# would escape the selected bucket entirely.
if [ -n "$PREFIX" ]; then
    prefix="$PREFIX"
    prefix_source="--prefix"
elif [ -n "$project_registry_jira" ]; then
    prefix="$project_registry_jira"
    prefix_source="registry jira_project"
elif [ -z "$project_dir" ] && [ -n "${JIRA_PROJECT_KEY:-}" ]; then
    prefix="$JIRA_PROJECT_KEY"
    prefix_source="JIRA_PROJECT_KEY"
else
    prefix="$(printf '%s' "$bucket" | tr '[:lower:]' '[:upper:]' | tr -cd 'A-Z0-9')"
    prefix_source="derived from --bucket"
fi
case "$prefix" in
    ''|*[!A-Z0-9]*)
        err "resolved prefix ($prefix_source) must be non-empty uppercase alphanumeric (A-Z0-9), got '$prefix'"
        exit 1
        ;;
esac
# `next` without an explicit --name derives the chain name from --doc's own
# basename (<PREFIX>-nextleg-<DATE><LETTER>-<NAME>.md) — a cross-bucket
# --doc flow must not force the operator to also repeat --name.
if [ "$CMD" = next ] && [ "$NAME_GIVEN" -ne 1 ]; then
    _doc_for_name="${DOC_ARG:-${CHIEF_DOC:-}}"
    if [ -n "$_doc_for_name" ]; then
        _stem_for_name="$(basename "$_doc_for_name")"
        _stem_for_name="${_stem_for_name%.md}"
        if [[ "$_stem_for_name" =~ ^[A-Z0-9]+-nextleg-[0-9]{4}-[0-9]{2}-[0-9]{2}[A-Z]{1,2}-(.+)$ ]]; then
            NAME="${BASH_REMATCH[1]}"
        fi
    fi
fi

# slugify --name too: it lands in a file path and a session name, so a raw
# '--name ../evil' or a name with spaces must not reach either verbatim.
name="$(slugify "$NAME")"
if [ -z "$name" ]; then
    err "--name resolved to an empty slug (got '$NAME')"
    exit 1
fi
# stop-chief-idle-guard (*-chief.lock), guard-chief-dispatch
# (*-chief.md) and chief-compact-reinject (-n name) all key on the -chief
# suffix, so a chief armed without it silently loses them. The bare default
# `chief` already yields the `…A-chief` doc. A pre-rename console name maps
# to its chief spelling; old_name keeps that spelling for the lookups that
# must still find a live chief-named chain.
name="$(chief_name "$name")"
case "$name" in
    chief|*-chief) ;;
    *)
        err "--name '$NAME' (slug '$name') must be 'chief' or end in '-chief' (the chief guards key on that suffix)"
        exit 1 ;;
esac
old_name="$(console_name "$name")"
date="$(date +%F)"
# successor_date: the day used for `next`'s SUCCESSOR name only.
# Defaults to today; --date overrides it so a 23:5x chief can pre-mint
# TOMORROW's chief without waiting for midnight. Nothing else (predecessor
# resolution, `new`) reads this — they keep using $date.
successor_date="$date"
if [ "$DATE_GIVEN" -eq 1 ]; then
    case "$DATE_ARG" in
        [0-9][0-9][0-9][0-9]-[0-9][0-9]-[0-9][0-9])
            # Shape alone isn't enough ('2026-99-99' matches it): round-trip
            # through the platform date(1) and require the output to equal
            # the input, so a shape-valid but nonexistent calendar date
            # (also '2026-02-30') is rejected too.
            _date_round_trip="$(date -d "$DATE_ARG" +%F 2>/dev/null)" || _date_round_trip="$(date -j -f %Y-%m-%d "$DATE_ARG" +%F 2>/dev/null)" || _date_round_trip=""
            [ "$_date_round_trip" = "$DATE_ARG" ] || { err "--date must be a real calendar date, got '$DATE_ARG'"; usage >&2; exit 2; }
            successor_date="$DATE_ARG"
            ;;
        *) err "--date must be YYYY-MM-DD, got '$DATE_ARG'"; usage >&2; exit 2 ;;
    esac
fi
state_dir="$root/$slug/$bucket"
# The chief model is the router's route for kind chief unless --model or
# CHIEF_MODEL names one (Fable, codex or agy included); no route refuses.
if [ -n "${MODEL:-}" ]; then
    model="$MODEL"
elif [ -n "${CHIEF_MODEL:-}" ]; then
    model="$CHIEF_MODEL"
elif ! model="$(node "$HERE/../../lanes/route.mjs" ask --kind chief --no-lanes 2>/dev/null | jq -er 'select(.refusal == null) | .model | strings' 2>/dev/null)" || [ -z "$model" ]; then  # swallow-ok: no route refuses the launch on the next line
    err "scripts/lanes/route.mjs gave no route for kind chief, so this chief has no model; fix the router, or pass --model <name> (or CHIEF_MODEL) to launch on a named model"
    exit 2
fi
fill_percent="${CHIEF_FILL_PERCENT:-45}"
# Resolve once for both printed and armed launches. An explicit
# --context overrides the chief-only environment choice and 1m default.
if [ "$CONTEXT_GIVEN" -eq 1 ]; then
    CHIEF_CONTEXT_RESOLVED_MODE="$CONTEXT"
else
    chief_context_default 1 "${CHIEF_CONTEXT:-}"
fi
console_autocompact="$(chief_context_autocompact "$CHIEF_CONTEXT_RESOLVED_MODE")"
launch_model="$(chief_context_strip_1m_suffix "$model")"
if [ "$CHIEF_CONTEXT_RESOLVED_MODE" = 1m ] && ! chief_context_model_is_fable "$launch_model" \
    && chief_context_model_takes_1m_suffix "$launch_model"; then
    launch_model="${launch_model}[1m]"
fi
# The launch line carries --autocompact and an Opus 5.5 id, which a
# CLI below the floor rejects at parse time. An --arm run refuses here, before
# any doc, lock or arm exists; a print-only or dry-run only warns.
_floor_dry=1
{ [ "$ARM" -eq 1 ] && [ "$DRY_RUN" -eq 0 ]; } && _floor_dry=0
claude_floor_gate chief.sh "$_floor_dry" "${HEADED_ARM_CLAUDE_CLI:-claude}" || exit 2

# launch_cmd <session> <doc> -- the command line printed for an operator to
# paste. No launcher runs for it, so the chief's durable launch
# row is written by the command itself (record-launch.sh, then claude), never
# when the line is merely printed -- a row for a chief nobody started would
# be indistinguishable from a real one. The row carries the mode/source/
# autocompact resolved above, the same values the claude flags below carry.
# `;` not `&&`: a row that cannot be written must not stop the chief.
# An --arm chief is launched by headed-arm.sh, which writes its own row; the
# line printed beside it is informational and is not pasted.
# The line opens with `cd <himmel checkout> && { ...; }` because the
# plugin prints it to an operator sitting in a FOREIGN repo, and the
# chief must start in himmel for its project hooks and GO gate. The group
# keeps a failed cd from falling through to claude in the wrong directory.
launch_cmd() {
    # The printed chief line carries the `console` plugin profile
    # (--settings), like the armed launch; fails closed (no profile, no line).
    local console_settings
    console_settings=$(bash "$HERE/../../lanes/profile-settings.sh" console) \
        || { err "the console plugin profile did not resolve; refusing to print a full-plugin-set console launch"; exit 2; }
    # Only the profile's MCP servers (--strict-mcp-config), as the
    # armed launch does; the flags sit between --model and --autocompact.
    local console_mcp mcp_flags=""
    console_mcp=$(bash "$HERE/../../lanes/profile-settings.sh" console --mcp-config) \
        || { err "the console MCP allowlist did not resolve; refusing to print a console launch with every user-level MCP server"; exit 2; }
    [ -z "$console_mcp" ] || mcp_flags="$(printf -- '--mcp-config %q --strict-mcp-config ' "$console_mcp")"
    # himmel's 1 KB chief brief replaces the dropped i-have-adhd plugin.
    local chief_brief
    chief_brief="$(cd "$HERE/../../.." && pwd)/docs/handover/chief-adhd-brief.md"
    [ -f "$chief_brief" ] || { err "the chief brief $chief_brief is missing; refusing to print a chief launch without it"; exit 2; }
    local claude_cmd
    # launch-guard-ok: printed hint, not an exec
    claude_cmd="$(printf '%s claude --settings %q --model %q %s--append-system-prompt-file %q --autocompact %s -n %s "load %s and continue"' \
        "$CHIEF_LAUNCH_ENV" "$console_settings" "$launch_model" "$mcp_flags" "$chief_brief" "$console_autocompact" "$1" "$2")"
    # No launcher binds a pasted chief on the bus, so the line runs claude
    # through chief-bus-exec.sh, which registers and binds it first; a line
    # pasted after that file is gone runs claude directly.
    local bus_opt=0
    console_bus_opted_in || bus_opt=$?
    [ "$bus_opt" -ne 2 ] || err "WARN the console bus profile probe failed ($bus_probe_out); the printed console line runs claude unbound"
    if [ "$bus_opt" -eq 0 ]; then
        local bus_exec
        bus_exec="$(printf 'bash %q %q ' "$HERE/chief-bus-exec.sh" "$1")"
        [ -z "$CHIEF_BUS_PREDECESSOR" ] || bus_exec+="$(printf -- '--predecessor %q ' "$CHIEF_BUS_PREDECESSOR")"
        claude_cmd="$(printf 'if [ -f %q ]; then %s-- %s; else %s; fi' "$HERE/chief-bus-exec.sh" "$bus_exec" "$claude_cmd" "$claude_cmd")"
    fi
    printf 'cd %q && { bash %q %s %s %s %s; %s; }' \
        "$repo" "$HERE/record-launch.sh" "$1" "$CHIEF_CONTEXT_RESOLVED_MODE" "$(chief_context_source_label "$CONTEXT_GIVEN")" "$console_autocompact" \
        "$claude_cmd"
}

# _console_sha256_8 <string> -- first 8 hex chars of sha256(<string>). Small
# per-script helper, matching the repo's own convention of duplicating this
# rather than centralizing it (already inlined the same way in
# queue-lock.sh's _ql_digest_of, artifact-sync.sh's sha256_of, and
# arm-resume.sh). Fails closed (exit 2, alongside this script's other
# unresolved-root/tooling cases) rather than silently falling back to an
# unhashed or truncated root, which would reopen the exact collision this
# digest exists to prevent.
_console_sha256_8() {
    if command -v sha256sum >/dev/null 2>&1; then
        printf '%s' "$1" | sha256sum | cut -d' ' -f1 | cut -c1-8
    elif command -v shasum >/dev/null 2>&1; then
        printf '%s' "$1" | shasum -a 256 | cut -d' ' -f1 | cut -c1-8
    else
        err "no sha256 hasher available (need sha256sum or shasum) to derive the per-chain work-dir digest"
        exit 2
    fi
}

# Two chiefs under DIFFERENT $HANDOVER_DIR roots that happen
# to agree on slug/bucket/prefix/date/letter/name would otherwise collide on
# the same signal/log path — touching one chain's signal could arm the
# other's successor. Folding a digest of the RESOLVED, CANONICALIZED root
# into the chain dir name fixes that; canonicalizing first (via the same
# _arm_realpath already used to normalize the root elsewhere) means two
# spellings of one root (a symlink alias, a trailing slash) still digest
# identically instead of splitting one chain's history in two.
root_canon="$(_arm_realpath "$root")"
root_digest="$(_console_sha256_8 "$root_canon")"

# _console_group_or_world_writable <dir> -- true if <dir>'s own permission
# bits allow group or other write. console_workdir_ensure only ever validates the CHILD it creates
# ($XDG_RUNTIME_DIR/himmel-chief); it never checks the PARENT
# ($XDG_RUNTIME_DIR itself). Unix permission semantics mean write access to
# a directory controls its entries regardless of the entries' own
# permissions (absent a sticky bit, which /tmp has but an arbitrary
# XDG_RUNTIME_DIR is not guaranteed to), so a group- or world-writable
# parent lets another local user swap the child out from under this
# process even after the child passed its own validation. A separate
# helper (rather than folding this into console_workdir_ensure) keeps that
# already-tested function's exact error-message wording untouched.
_console_group_or_world_writable() {
    local mode
    mode=$(stat -c %a "$1" 2>/dev/null || stat -f %Lp "$1" 2>/dev/null)  # gnu-ok: GNU stat -c is paired with the BSD stat -f fallback on this same line
    [ -n "$mode" ] || return 0  # unreadable bits: fail closed, treat as writable so the caller falls back
    local oth="${mode: -1}" grp="${mode%?}"
    grp="${grp: -1}"
    case "$oth$grp" in
        *2*|*3*|*6*|*7*) return 0 ;;
        *) return 1 ;;
    esac
}

# The default work dir is a PREDICTABLE path
# (${TMPDIR:-/tmp}/himmel-chief-<uid>) another local user could pre-create
# — as a directory they own, or as a symlink elsewhere — before this
# process's first run; `mkdir -p` silently accepts an existing directory
# regardless of who made it or what it actually resolves to. Prefer
# $XDG_RUNTIME_DIR/himmel-chief (already a per-user 0700 directory on
# systemd hosts) when it is set AND already owned by this uid AND not
# itself group- or world-writable; otherwise fall back to the uid-qualified
# /tmp path. Modeled directly on headed-arm.sh's LOCKDIR hardening:
# `-L` before `-d` before `-O` (plain test operators, no
# stat/uid comparison needed), then a stat-based permission-bit check for
# the GNU/BSD split. Exit 3 is a new, distinct code for this whole class of
# refusal — never conflated with the exit-1 usage errors or the exit-2
# unresolved-root/tooling errors above.
if [ -n "${XDG_RUNTIME_DIR:-}" ] && [ -d "$XDG_RUNTIME_DIR" ] && [ -O "$XDG_RUNTIME_DIR" ] \
    && ! _console_group_or_world_writable "$XDG_RUNTIME_DIR"; then
    _console_default_workdir="$XDG_RUNTIME_DIR/himmel-chief"
else
    _console_default_workdir="${TMPDIR:-/tmp}/himmel-chief-$(id -u)"
fi
# CHIEF_WORK_DIR is a durable test/operator seam, not an escape hatch from
# this hardening: an override is exactly as reachable by another local user
# guessing or being told the path as the default is, so it goes through the
# SAME validation rather than being trusted outright.
workdir="${CHIEF_WORK_DIR:-$_console_default_workdir}"

# _console_dir_component_unsafe <dir> -- true if <dir> is group- or
# world-writable AND (lacks the sticky bit OR the sticky bit is present but
# <dir> is owned by neither root nor us). console_workdir_ensure (below) validates only $workdir
# itself, in every one of its three origins -- the XDG_RUNTIME_DIR default,
# a CHIEF_WORK_DIR override, or the TMPDIR fallback. The XDG_RUNTIME_DIR
# case alone got a parent check (the `if` above deciding whether to prefer
# it); the override and TMPDIR-fallback parents would be left
# unchecked, so another local user with write access to either parent could
# still swap the (already-validated) work dir out from under this process,
# same as the XDG_RUNTIME_DIR case. A sticky bit changes that: it restores
# per-entry protection inside an otherwise world-writable directory -- but
# ONLY against users who are neither the entry's owner, the directory's
# owner, nor root; the directory's OWNER can still rename/unlink entries
# inside their own directory regardless of the sticky bit, so a sticky directory owned by an attacker is not
# actually safe -- the exemption must also require the directory itself be
# owned by root or by us. This is exactly what makes plain /tmp (mode 1777,
# root-owned) a safe TMPDIR-fallback parent despite being world-writable,
# and is why the plain group/world-writable check the XDG_RUNTIME_DIR
# preference above uses needs no such exemption (XDG_RUNTIME_DIR is never
# expected to need a sticky-bit exception: a systemd-provided one is 0700,
# and an operator-provided one is a config choice, not a shared temp dir).
_console_dir_component_unsafe() {
    local owner
    owner=$(stat -c %u "$1" 2>/dev/null || stat -f %u "$1" 2>/dev/null)  # gnu-ok: GNU stat -c is paired with the BSD stat -f fallback on this same line
    [ -n "$owner" ] || return 0  # unreadable owner: fail closed, treat as unsafe
    if [ "$owner" != "0" ] && [ "$owner" != "$(id -u)" ]; then
        # An attacker-owned
        # directory is unsafe REGARDLESS of its current permission bits --
        # its owner can chmod it to add write access (or already has owner
        # write access even at e.g. mode 0755) at any point after this
        # check runs, so ownership by neither root nor us is disqualifying
        # on its own, before even looking at group/world-writable bits.
        return 0
    fi
    local mode
    # #1413: BSD %Lp drops the sticky bit (/tmp -> 777); %Mp%Lp keeps it (1777), like GNU %a.
    mode=$(stat -c %a "$1" 2>/dev/null || stat -f %Mp%Lp "$1" 2>/dev/null)  # gnu-ok: GNU stat -c is paired with the BSD stat -f fallback on this same line
    [ -n "$mode" ] || return 0  # unreadable bits: fail closed, treat as unsafe
    local oth="${mode: -1}" grp="${mode%?}"
    grp="${grp: -1}"
    case "$oth$grp" in
        *2*|*3*|*6*|*7*) : ;;  # group/world-writable -- fall through to the sticky check
        *) return 1 ;;  # trusted owner, not group/world-writable: safe
    esac
    local sticky=0
    if [ "${#mode}" -ge 4 ]; then
        case "${mode:0:1}" in
            1|3|5|7) sticky=1 ;;
        esac
    fi
    [ "$sticky" -eq 1 ] && return 1  # trusted owner + sticky: non-owners can't rename/unlink our entry: safe
    return 0  # trusted owner but group/world-writable without sticky: other non-owning local users could tamper
}
# _console_ancestor_unsafe <dir> -- true if <dir> or any of its existing
# ancestors is unsafe per _console_dir_component_unsafe. Checking only the immediate parent leaves the
# REST of the ancestor chain unchecked -- a local user with write access to
# a GRANDPARENT (or higher) can rename/replace that ancestor, substituting
# the entire subtree beneath it (including an immediate parent that, in
# isolation, looks perfectly safe), so every existing ancestor up to the
# filesystem root must be checked, not just the nearest one. A non-existent
# ancestor is skipped (mirroring the existing single-parent check): `mkdir -p`
# will create it, and its own ancestors are still walked and checked.
_console_ancestor_unsafe() {
    local d="$1" prev=""
    while [ "$d" != "$prev" ]; do
        if [ -d "$d" ] && _console_dir_component_unsafe "$d"; then
            return 0
        fi
        prev="$d"
        d="$(dirname "$d")"
    done
    return 1
}
# The ancestor walk is a
# lexical `dirname` loop -- on a RELATIVE workdir (e.g. CHIEF_WORK_DIR=work)
# `dirname` stops at "." after one step ("." is its own dirname), so only the
# current working directory itself is ever checked, never anything above it.
# Canonicalizing to an absolute path first (the same _arm_realpath already
# used to normalize the handover root above) makes the walk always reach the
# real filesystem root regardless of how workdir was spelled.
_console_workdir_abs="$(_arm_realpath "$workdir")"
_console_workdir_parent="$(dirname "$_console_workdir_abs")"
if _console_ancestor_unsafe "$_console_workdir_parent"; then
    err "refusing to use work dir '$workdir' — its parent directory '$_console_workdir_parent' (or an ancestor of it) is group- or world-writable without adequate sticky-bit/ownership protection, so another local user could replace it out from under this process"
    exit 3
fi
# Ancestor validation above runs
# against the CANONICALIZED path, so every use below this point (creation,
# chain_dir) must use that path rather than the ORIGINAL $workdir spelling -- if a symlink
# in one of workdir's own path components resolved to a safe tree at
# validation time, an attacker could repoint that symlink before the actual
# create/access below, and the two would silently diverge. Adopting the
# already-validated canonical path for every subsequent use closes that
# window: what was checked is exactly what gets used. This MUST run before
# the reassignment below: `realpath -m` resolves a symlink at $workdir's own
# last component away entirely, so console_workdir_ensure's own -L check
# would never see it once $workdir has already been replaced by its
# resolved form (case 27's pre-created-symlink-as-workdir regression).
if [ -L "$workdir" ]; then
    err "refusing to use work dir '$workdir' — it is a SYMLINK, so this process does not control what it actually resolves to"
    exit 3
fi
workdir="$_console_workdir_abs"

# _console_mkdir_chain_safe <dir> -- create <dir> and every missing ancestor
# ONE COMPONENT AT A TIME (never a single `mkdir -p`), validating ownership
# of each component the instant it exists -- whether because this call just
# created it or because it was already there. `_console_ancestor_unsafe` above only walks EXISTING
# ancestors -- a missing one is skipped on the assumption that `mkdir -p`
# will create it safely -- but `mkdir -p` silently adopts any ancestor an
# attacker races into existence between that walk and this create step, with
# NO ownership check of its own, and that attacker-owned ancestor can later
# be used to replace the whole subtree beneath it. Building the chain
# top-down with plain `mkdir` (no -p) closes the window: each `mkdir` either
# succeeds (so this process owns the new directory, created at mode 0700 --
# unconditionally safe) or fails because the component already exists, in
# which case it is validated exactly like a pre-existing ancestor before
# anything is created beneath it.
_console_mkdir_chain_safe() {
    local target="$1" prefix="$1" p
    local -a missing=()
    while [ ! -e "$prefix" ]; do
        missing=("$prefix" ${missing[@]+"${missing[@]}"})
        prefix="$(dirname "$prefix")"
        [ "$prefix" = "/" ] && break
    done
    # The scan above just stops at the first EXISTING directory and hands it to
    # the create loop below as a trusted base -- but "existing" only means
    # existing NOW, at scan time, not at the time the OUTER ancestor-unsafe
    # walk (which ran before this function was ever called) last looked. An
    # attacker who races a brand-new ancestor into existence in that window
    # becomes this scan's stopping point and would otherwise never be
    # checked at all. Re-running the same ancestor walk against it here --
    # right before it is trusted -- closes that window.
    if _console_ancestor_unsafe "$prefix"; then
        err "refusing to use work dir '$target' — its ancestor '$prefix' (or one above it) is unsafe, and appeared after the initial check ran"
        exit 3
    fi
    # `${missing[@]+...}` -- `missing` is empty whenever the work
    # dir already exists, and bash < 4.4 (macOS 3.2) aborts a bare
    # "${missing[@]}" of an empty array under `set -u`.
    for p in ${missing[@]+"${missing[@]}"}; do
        # shellcheck disable=SC2174
        if ! mkdir -m 0700 "$p" 2>/dev/null; then
            if [ -L "$p" ] || [ ! -d "$p" ] || _console_dir_component_unsafe "$p"; then
                err "refusing to use work dir '$target' — could not safely create ancestor '$p': it was raced into existence by something this process does not control"
                exit 3
            fi
        fi
    done
}
# console_workdir_ensure <dir> -- create at 0700 if absent, then ALWAYS
# validate what actually exists at $d afterward -- never return early on a
# bare mkdir success. `mkdir -p` is a documented no-op on a path that already
# exists (including one whose last component is a symlink resolving to a
# directory), so a hostile dir/symlink planted in the TOCTOU window between
# the existence check below and the mkdir call would otherwise be silently
# trusted; falling through into the same checks a pre-existing directory gets
# closes that race, since -L/-O/permission-bits are evaluated on whatever is
# actually at $d now, not on what mkdir believes it created. This is also why
# a passing directory is never chmod'd here: fixing up an existing hostile
# dir's mode would let it pass while the attacker still owns it, laundering
# exactly the thing this check exists to catch.
console_workdir_ensure() {
    local d="$1"
    if [ ! -e "$d" ] && [ ! -L "$d" ]; then
        _console_mkdir_chain_safe "$d"
    fi
    if [ -L "$d" ]; then
        err "refusing to use work dir '$d' — it is a SYMLINK, so this process does not control what it actually resolves to"
        exit 3
    fi
    if [ ! -d "$d" ]; then
        err "refusing to use work dir '$d' — it is not a directory"
        exit 3
    fi
    if [ ! -O "$d" ]; then
        err "refusing to use work dir '$d' — it is not owned by this user"
        exit 3
    fi
    local mode
    mode=$(stat -c %a "$d" 2>/dev/null || stat -f %Lp "$d" 2>/dev/null)  # gnu-ok: GNU stat -c is paired with the BSD stat -f fallback on this same line
    if [ -z "$mode" ]; then
        err "refusing to use work dir '$d' — could not read its permission bits"
        exit 3
    fi
    local oth="${mode: -1}" grp="${mode%?}"
    grp="${grp: -1}"
    case "$oth$grp" in
        *2*|*3*|*6*|*7*)
            err "refusing to use work dir '$d' — it is group- or world-writable"
            exit 3
            ;;
    esac
}
console_workdir_ensure "$workdir"

# Namespaced by chain identity (slug+bucket+root digest), NOT just session
# name: the session name is keyed on <PREFIX>-nextleg-<date><letter>-<name>
# only (the established, fleet-wide convention — out of scope to change), so
# two chains that differ just by bucket, or just by handover root, but share
# everything else would otherwise collide on the SAME signal/log path and
# touching one chain's signal could arm the other's successor.
chain_dir="$workdir/${slug}-${bucket}-${root_digest}"
# 10# forces base-10: DEADLINE_MIN passed the digits-only check above, but a
# leading zero (e.g. "08") is otherwise read as octal in arithmetic context,
# and 8/9 are not valid octal digits.
deadline_epoch=$(( $(date +%s) + 10#$DEADLINE_MIN * 60 ))
template_dir="${CHIEF_TEMPLATE_DIR:-$repo/docs/handover}"
console_template="$template_dir/chief-template.md"
handoff_template="$template_dir/chief-handoff-template.md"
kit="$repo/scripts/handover/chief-kit"
standing_rules_template="$template_dir/standing-rules-template.md"

seed_standing_rules() {
    local f="$state_dir/specs/standing-rules.md" tmp
    { [ -e "$f" ] || [ -L "$f" ]; } && return 0
    [ -f "$standing_rules_template" ] || { err "WARNING missing $standing_rules_template, $f not seeded"; return 0; }
    if ! { mkdir -p "$state_dir/specs" && tmp=$(mktemp "$state_dir/specs/.standing-rules.XXXXXX"); }; then
        err "WARNING could not seed $f"
        return 0
    fi
    if cp "$standing_rules_template" "$tmp" && chmod 644 "$tmp" && ln "$tmp" "$f"; then
        echo "standing-rules: seeded $f"
    elif ! [ -e "$f" ]; then
        err "WARNING could not seed $f"
    fi
    rm -f "$tmp"
}

# --- new --------------------------------------------------------------
cmd_new() {
    [ -f "$console_template" ] || { err "missing template $console_template"; exit 2; }

    if [ "$DRY_RUN" -eq 1 ]; then
        local letter
        letter="$(find_free_letter)" || { err "all letters A-Z, AA-ZZ (past ZZ) are taken for today's '$name' console in $state_dir"; exit 1; }
        local doc="$state_dir/${prefix}-nextleg-${date}${letter}-${name}.md"
        local session="${prefix}-nextleg-${date}${letter}-${name}"
        local fill_signal="$chain_dir/sig-$session"
        local log="$chain_dir/launch-$session.log"
        echo "would-doc: $doc"
        echo "would-session: $session"
        echo "would-kit: $kit"
        if [ -n "$project_dir" ]; then
            echo "would-project: $project_dir"
        fi
        launch_line=$(launch_cmd "$session" "$doc") || exit $?
        echo "would-launch: $launch_line"
        if [ "$ARM" -eq 1 ]; then
            echo "would-armed: name=$session doc=$doc signal=$fill_signal deadline=$deadline_epoch log=$log"
            echo "would-arm-log: $log"
        fi
        return 0
    fi

    mkdir -p "$state_dir"
    seed_standing_rules
    # Claim a letter by ATOMIC EXCLUSIVE CREATE, never scan-then-create (the
    # repo's own convention — see headed-arm.sh): two
    # concurrent `new` runs racing a plain find_free_letter could both pick
    # the same free letter, and the second would truncate the first's doc
    # before either took its queue lock. `set -C` (noclobber) makes `: >`
    # refuse an existing target instead of overwriting it; on a collision
    # (either a real pre-existing doc or a losing race) this advances to the
    # next letter rather than failing.
    local letter="A" doc create_error claimed=0
    set -C
    while :; do
        if [ -e "$state_dir/${prefix}-nextleg-${date}${letter}-${old_name}.md" ]; then
            letter="$(next_letter "$letter")" || break
            continue
        fi
        doc="$state_dir/${prefix}-nextleg-${date}${letter}-${name}.md"
        if create_error="$( { : > "$doc"; } 2>&1 )"; then
            claimed=1
            break
        fi
        # Only an existing document (or symlink reserved by another caller)
        # is a collision. Other failures must keep their actual diagnostic.
        if [ ! -f "$doc" ] && [ ! -L "$doc" ]; then
            set +C
            err "could not create console doc $doc: $create_error"
            exit 1
        fi
        letter="$(next_letter "$letter")" || break
    done
    set +C
    [ "$claimed" -eq 1 ] || { err "all letters A-Z, AA-ZZ (past ZZ) are taken for today's '$name' console in $state_dir"; exit 1; }
    local session="${prefix}-nextleg-${date}${letter}-${name}"
    # The Telegram inbox, resolved here (same default as
    # arm-resume.sh / bus.ts) so step 10/11 print a literal, runnable path.
    local inbox="${BRIDGE_ROOT:-$HOME/.claude/handover/bridge}/consoles/${session}.md"
    local fill_signal="$chain_dir/sig-$session"
    local log="$chain_dir/launch-$session.log"

    # Resolve the launch line (and so the chief profile) BEFORE
    # the lock and the render, as cmd_next does before clearing its cleanup
    # trap: a profile refusal must leave neither a rendered doc nor a held lock.
    # The doc claimed above is still the empty placeholder, so remove it.
    local launch_rc=0
    launch_line=$(launch_cmd "$session" "$doc") || launch_rc=$?
    if [ "$launch_rc" -ne 0 ]; then
        rm -f "$doc"
        exit "$launch_rc"
    fi

    echo "doc: $doc"
    echo "session: $session"
    echo "kit: $kit"

    # The lock is what makes a chief single-writer — starting one without
    # it is exactly the failure the lock exists to prevent. Abort before the
    # launch line and before any arm; the written doc is left in place
    # (harmless — a later `new` bumps the letter, and the letter claim above
    # already reserved it regardless of what happens here).
    #
    # Acquired BEFORE the render (not after, as earlier rounds had it): the
    # token this prints is embedded into the document itself via
    # {{RELEASE_TOKEN}}, so ACTION ZERO can adopt it from the doc it already
    # loaded instead of depending on operator scrollback — and on --arm,
    # nothing else could ever have delivered it to the launched chief at
    # all (do_arm's own argv carries no token, and the per-session
    # token file is keyed to THIS process, not the one `--arm` launches).
    # Only stdout is captured (not stderr): queue-lock.sh's own diagnostics
    # ("stderr says which" on a takeover) still stream live; only the
    # release-token line needs to reach the render. Printed back out below,
    # in the same position this contract has always used, so nothing is
    # silently swallowed.
    local lock_out release_token
    if ! lock_out="$(HANDOVER_DIR="$root" QUEUE_LOCK_ON_BEHALF=1 bash "$repo/scripts/handover/queue-lock.sh" acquire "$doc")"; then
        err "WARNING queue-lock acquire failed for $doc — refusing to launch without the lock (doc left in place)"
        exit 1
    fi
    release_token="$(printf '%s\n' "$lock_out" | sed -n 's/^release-token: //p')"
    # Acquire now prints the token backticked
    # ("release-token: `<token>`"), so this extraction would otherwise embed
    # the backticks into {{RELEASE_TOKEN}} too -- strip a matched pair.
    # Tolerates the pre-2910 bare form too -- a no-op when there are no
    # backticks to strip.
    release_token="${release_token#\`}"
    release_token="${release_token%\`}"
    if [ -z "$release_token" ]; then
        err "queue-lock acquire for $doc reported success but printed no release-token line — refusing to render a document with an empty or bogus token"
        exit 1
    fi

    render_template "$console_template" "$doc" \
        FLEET_MANIFEST "${doc%.md}.fleet.json" \
        FLEET_MANIFEST_NOTE "none carried (first console of the chain); create it with fleet-manifest.sh add" \
        AZ_FLAGS "--acquire --render-workers --summary \"${doc%.md}.action-zero.txt\"" \
        LETTER "$letter" \
        PREDECESSOR "none — first console of the chain" \
        PREDECESSOR_HANDOFF "none" \
        SESSION_NAME "$session" \
        INBOX "$inbox" \
        HANDOVER_ROOT "$root" \
        STATE_DIR "$state_dir" \
        REPO "$repo" \
        PREFIX "$prefix" \
        BUCKET "$bucket" \
        KIT "$kit" \
        FILL_SIGNAL "$fill_signal" \
        FILL_PERCENT "$fill_percent" \
        RELEASE_TOKEN "$release_token" \
        BOARD_URL "none yet — render it locally at ACTION ZERO step 12" \
        TRACKER_URL "none" \
        CARRIED_LIVE_STATE "epics: none
decisions: none
$(declared_release_line)" \
        CARRIED_DIRECTION "Chain order: none yet (first console of the chain). In work: nothing. Waits on the operator: nothing." \
        MODEL "$model" \
        PROJECT "$project_doc_value"
    doc_budget_report "$doc"

    console_metadata "$inbox"
    printf '%s\n' "$lock_out"

    echo "launch: $launch_line"

    if [ "$ARM" -eq 1 ]; then
        do_arm "$session" "$doc" "$fill_signal" "$log"
    fi
}

# --- next -------------------------------------------------------------

# resolve_predecessor -- print the predecessor doc path, per the precedence
# in the header: --doc, CHIEF_DOC, today's highest letter, else the
# newest <PREFIX>-nextleg-*-<NAME>.md by name sort.
resolve_predecessor() {
    if [ -n "$DOC_ARG" ]; then
        printf '%s' "$DOC_ARG"
        return 0
    fi
    if [ -n "${CHIEF_DOC:-}" ]; then
        printf '%s' "$CHIEF_DOC"
        return 0
    fi
    # Bijective base-26 letters ("AA" < "B" lexically, even though AA is the
    # LATER letter) break a plain name sort: rank candidates by letter_value,
    # never by string comparison.
    local cand best_cand="" best_val=0 base stem letter_part val
    for cand in "$state_dir/${prefix}-nextleg-${date}"*"-${name}.md" "$state_dir/${prefix}-nextleg-${date}"*"-${old_name}.md"; do
        [ -f "$cand" ] || continue
        base="$(basename "$cand")"
        stem="${base%.md}"
        letter_part="${stem%-"$name"}"
        [ "$letter_part" = "$stem" ] && letter_part="${stem%-"$old_name"}"
        [ "$letter_part" = "$stem" ] && continue
        letter_part="${letter_part#"${prefix}-nextleg-${date}"}"
        case "$letter_part" in
            [A-Z]|[A-Z][A-Z]) ;;
            *) continue ;;
        esac
        val="$(letter_value "$letter_part")"
        if [ "$val" -gt "$best_val" ]; then
            best_val="$val"
            best_cand="$cand"
        fi
    done
    [ -n "$best_cand" ] && { printf '%s' "$best_cand"; return 0; }
    # Glob instead of `find -maxdepth` (GNU-only). Unlike the same-day scan
    # above, this crosses dates, so a plain name sort would still be right
    # for the date part (ISO sorts lexically) but wrong for the letter part
    # for the same AA-vs-B reason — build a composite date+numeric-letter key
    # and compare THAT, never the raw filename. An unmatched glob expands to
    # the literal pattern (no nullglob here), so each candidate is
    # existence-checked before it can win. The directory and name stay
    # QUOTED and only the wildcard is bare: building the whole pattern into
    # one variable and leaving `$pattern` unquoted word-splits on IFS (a
    # space in the handover root, say) before globbing ever runs.
    local newest="" newest_key="" prefix_part cdate cletter key
    for cand in "$state_dir/${prefix}-nextleg-"*"-${name}.md" "$state_dir/${prefix}-nextleg-"*"-${old_name}.md"; do
        [ -f "$cand" ] || continue
        base="$(basename "$cand")"
        stem="${base%.md}"
        prefix_part="${stem%-"$name"}"
        [ "$prefix_part" = "$stem" ] && prefix_part="${stem%-"$old_name"}"
        [ "$prefix_part" = "$stem" ] && continue
        if [[ "$prefix_part" =~ ^.*-nextleg-([0-9]{4}-[0-9]{2}-[0-9]{2})([A-Z]{1,2})$ ]]; then
            cdate="${BASH_REMATCH[1]}"
            cletter="${BASH_REMATCH[2]}"
        else
            continue
        fi
        key="${cdate}-$(printf '%03d' "$(letter_value "$cletter")")"
        if [ -z "$newest_key" ] || [[ "$key" > "$newest_key" ]]; then
            newest_key="$key"
            newest="$cand"
        fi
    done
    [ -n "$newest" ] || return 1
    printf '%s' "$newest"
}

# The text of every bucket decisions file a decisions: line names
# (specs/decisions/chief-decisions-<date>.md, relative to the bucket), one
# after another. Fails when the line names none, or one is not a readable file.
# Args: line, bucket dir.
decisions_files_text() {
    local line="$1" dir="$2" f n=0
    while IFS= read -r f; do
        [ -f "$dir/$f" ] && [ -r "$dir/$f" ] || return 1
        cat "$dir/$f" || return 1
        n=$((n + 1))
    done < <(printf '%s\n' "$line" | grep -oE 'specs/decisions/(chief|console)-decisions-[0-9-]*\.md')
    [ "$n" -gt 0 ]
}

# A decisions: line keeps every operator ruling when it names a bucket
# decisions file and every numbered "(N) " entry of the predecessor's line, and
# of the decisions files that line names, is found verbatim in the outgoing line
# or the files it names, as a whole entry: an entry runs to the next "(N) " or
# the end of its line, so a heading in a decisions file is part of no entry and
# a ruling with words appended is not the ruling. Fails closed: an
# unreadable file or no numbered entry fails, and the first entry not found is
# printed to stderr.
# Args: predecessor line, outgoing line, bucket dir.
decisions_kept_verbatim() {
    local prev="$1" out="$2" dir="$3" have need
    have="$(decisions_files_text "$out" "$dir")" || return 1
    # A spilled line, numbered or not, is kept whole in a file the outgoing line
    # names, or by the pointer to it carried unchanged.
    [ "$prev" != "$out" ] || return 0
    printf '%s\n' "$have" | sed -n 's/^decisions:[[:space:]]*//p' | grep -Fx -e "$prev" >/dev/null && return 0
    need="$prev"
    case "$prev" in
        *specs/decisions/chief-decisions-*|*specs/decisions/console-decisions-*)
            need="$need"$'\n'"$(decisions_files_text "$prev" "$dir")" || return 1 ;;
    esac
    awk '
        function entries(line,    rest, len, entry, k) {
            rest = line; k = 0
            while (match(rest, /\([0-9]+\) /)) {
                rest = substr(rest, RSTART); len = RLENGTH
                if (match(substr(rest, len + 1), /\([0-9]+\) /)) {
                    entry = substr(rest, 1, len + RSTART - 1); rest = substr(rest, len + RSTART)
                } else { entry = rest; rest = "" }
                sub(/[[:space:]]+$/, "", entry); got[++k] = entry
            }
            return k
        }
        FNR == NR { for (i = entries($0); i > 0; i--) have[got[i]] = 1; next }
        {
            k = entries($0)
            for (i = 1; i <= k; i++) {
                n++
                if (!(got[i] in have)) { print "  not found verbatim: " substr(got[i], 1, 100) > "/dev/stderr"; bad = 1; exit 1 }
            }
        }
        END { if (!bad && !n) { print "  no numbered (N) entry in the predecessor decisions" > "/dev/stderr"; exit 1 } }
        ' <(printf '%s\n%s\n' "$out" "$have") <(printf '%s\n' "$need")
}

# Refuse a handover whose <field>: Live-state line is missing or a
# placeholder (for `decisions:`, also shorter or, once the predecessor's names
# a decisions file, any length, unless decisions_kept_verbatim)
# where the doc the outgoing chief itself succeeded (named on its first line)
# had a real one, unless its Results carry a `<MARKER>: <reason>` bullet. No
# predecessor, or one without a real line, passes. `priority:` shrinks as its
# keys ship, so it is held to presence only, and a PRIORITY-PRUNE bullet
# (priority-prune.sh --apply) also exempts it.
# Args: field, drop marker, outgoing doc, outgoing Live state.
check_live_line_kept() {
    local field="$1" marker="$2" outgoing="$3" live="$4" prev_name prev_doc prev_line out_line why="" prune=""
    [ "$field" != priority ] || prune="|PRIORITY-PRUNE"
    prev_name="$(sed -n '1s/^.* successor to \([^ ]*\.md\).*$/\1/p' "$outgoing")"
    [ -n "$prev_name" ] || return 0
    prev_doc="$(dirname "$outgoing")/$prev_name"
    [ -f "$prev_doc" ] || return 0
    prev_line="$(awk -v k="$field:" '
        $0 == "## Live state" { f = 1; next }
        f && /^## / { exit }
        f && index($0, k) == 1 { sub(/^[^:]*:[[:space:]]*/, ""); print; exit }
    ' "$prev_doc")"
    case "$prev_line" in ""|none|"none "*|"<"*) return 0 ;; esac
    out_line="$(printf '%s\n' "$live" | sed -n "s/^$field:[[:space:]]*//p" | head -n 1)"
    case "$out_line" in
        ""|none|"none "*|"<"*) ;;
        *) case "$field:$prev_line" in decisions:*specs/decisions/chief-decisions-*|decisions:*specs/decisions/console-decisions-*) ;;
               *) { [ "$field" != decisions ] || [ "${#out_line}" -ge "${#prev_line}" ]; } && return 0 ;; esac
           if [ "$field" = decisions ]; then
               why="$(decisions_kept_verbatim "$prev_line" "$out_line" "$(dirname "$outgoing")" 2>&1 >/dev/null)" && return 0
           fi ;;
    esac
    # a here-string, not a pipe: `grep -q` quits at the first match, and under pipefail the writer's SIGPIPE would read as no match
    grep -Eq "^- .*($marker$prune):[[:space:]]*[^[:space:]<]" <<< "$(awk '$0 == "## Results" { f = 1; next } f && /^## / { f = 0 } f' "$outgoing")" && return 0
    err "refusing to hand over: the $field: line in $outgoing is missing, a placeholder, shorter than its predecessor's or drops one of its rulings ($prev_name):"
    err "  predecessor: $field: $prev_line"
    [ -z "$why" ] || err "$why"
    err "  restore it, or record a Results bullet '$marker: <reason>' and retry"
    [ "$field" != decisions ] || err "  or move rulings verbatim to specs/decisions/chief-decisions-<date>.md in the bucket and name that file on the line"
    return 1
}

# The body of a doc's `## Current direction` block, without its `>` guidance lines.
# Args: doc.
direction_block() {
    awk '$0 == "## Current direction" { f = 1; next } f && /^## / { exit } f && !/^>/' "$1"
}

# Refuse a handover whose outgoing doc has no real `## Current direction` block:
# absent, empty, `none`, or only a `<...>` placeholder.
# Args: outgoing doc.
check_direction_real() {
    local body first
    body="$(direction_block "$1")"
    first="$(printf '%s\n' "$body" | sed -n '/[^[:space:]]/{p;q;}' | sed 's/^[[:space:]]*//')"
    case "$first" in
        ""|none|"none "*|"<"*) ;;
        *) return 0 ;;
    esac
    err "refusing to hand over: $1 has no real '## Current direction' block (absent, empty or a placeholder)."
    err "  write the chain order, what is in work and what waits on the operator, then retry"
    return 1
}

check_direction_companions() {
    local doc="$1" base body results pointer rel f bad="" listed="" found=0
    body="$(direction_block "$doc")"
    grep -Eq '^(OPERATOR|CHIEF) [^(]*, decisions? [0-9]+(, [0-9]+)*( \((carry|standing|not marked binding)\))?: ' <<< "$body" || return 0
    results="$(awk '$0 == "## Results" { f = 1; next } f && /^## / { f = 0 } f' "$doc")"
    ! grep -Eq "^- .*DIRECTION-COMPANION-LOST:[[:space:]]*[^[:space:]<]" <<< "$results" || return 0
    base="$(dirname "$doc")"
    # a here-string, not a pipe: `grep -m 1` quits at the first match, and under pipefail the writer's SIGPIPE blanked the pointer
    pointer="$(grep -m 1 '^Full original text' <<< "$body")" || pointer=""
    if [ -z "$pointer" ]; then
        for f in "$base"/specs/decisions/chief-direction-*.md; do
            if [ -e "$f" ]; then listed="$listed ${f#"$base"/}"; fi
        done
        err "refusing to hand over: the Current direction in $doc was shortened to one-line readings, but the line beginning 'Full original text' that names the full text of every ruling is gone."
        if [ -n "$listed" ]; then listed="the bucket holds${listed}"; else listed="the bucket holds no chief-direction file, so the full text is lost"; fi
        err "  repair: put the 'Full original text' line back in the block, naming the companion files ($listed), or record a Results bullet 'DIRECTION-COMPANION-LOST: <reason>' and retry"
        return 1
    fi
    for rel in $(printf '%s\n' "$pointer" | grep -o 'specs/decisions/chief-direction-[A-Za-z0-9._-]*\.md'); do
        found=1
        if [ ! -r "$base/$rel" ]; then
            bad="$bad $rel (missing)"
        elif ! grep -Eqv '^(# Current direction, full text.*|[[:space:]]*)$' "$base/$rel"; then
            bad="$bad $rel (empty)"
        fi
    done
    [ "$found" -eq 1 ] || bad=" (the pointer line names no companion file)"
    [ -n "$bad" ] || return 0
    err "refusing to hand over: the Current direction in $doc names direction companion files that are not whole:${bad}"
    err "  repair: restore${bad} from a snapshot or git (each holds the byte for byte text of its rulings), or record a Results bullet 'DIRECTION-COMPANION-LOST: <reason>' and retry"
    return 1
}

# Refuse a handover whose `workers:` line has no worker span while a non-lockless manifest worker holds a queue lock,
# so the successor never gets `workers: none`; each is named with the live-state.sh command the chief fills it with
# (this check fills no nonce; carry_live_workers seeds a live worker that has no span or a well-formed NONCE-UNKNOWN span).
# A `<...>` placeholder, an absent line, an absent, unreadable or empty manifest, and rows with no held lock (not 11/12) pass.
# Args: outgoing doc, outgoing Live state.
check_workers_listed() {
    local doc="$1" live="$2" key=workers value rows label ldoc rc named="" cmd="" NL=$'\n'
    if ! printf '%s\n' "$live" | awk '/^workers:/ { f = 1 } END { exit !f }' && legacy_names_on; then key=legs; fi
    printf '%s\n' "$live" | awk -v k="$key:" 'index($0, k) == 1 { f = 1 } END { exit !f }' || return 0
    value="$(seeded_live_field "$live" "$key")"
    case "$value" in "<"*) return 0 ;; esac
    # shellcheck disable=SC2016  # the backticks in the span pattern are literal
    printf '%s\n' "$value" | awk '/`[A-Za-z0-9_.-]+:[^` \t:]+:[^` \t:]+:[^` \t:]+`/ { f = 1 } END { exit f }' || return 0
    [ -f "${doc%.md}.fleet.json" ] || return 0
    rows="$(jq -r "$JQ_W"'W[] | select(.lockless != true) | [.label // "", .doc // ""] | @tsv' "${doc%.md}.fleet.json" 2>/dev/null)" || return 0  # swallow-ok: an unreadable manifest leaves the open set unknown, as open_legs_block does
    while IFS=$'\t' read -r label ldoc; do
        [ -n "$label" ] && [ -n "$ldoc" ] || continue
        rc=0
        HANDOVER_DIR="$root" bash "$repo/scripts/handover/queue-lock.sh" status "$ldoc" >/dev/null 2>&1 || rc=$?
        case "$rc" in 11|12) ;; *) continue ;; esac
        ldoc="${ldoc##*/}"
        named="$named  $label ${ldoc%.md}$NL"
        cmd="$cmd --nonce $label=<nonce>"
    done <<EOF
$rows
EOF
    [ -n "$named" ] || return 0
    err "refusing to hand over: the $key: line in $doc lists no worker, but these open workers hold a queue lock:"
    printf '%s' "$named" >&2
    err "  fill the line from the fleet manifest with the nonce you hold for each, then retry:"
    err "  bash $kit/live-state.sh $doc$cmd"
    return 1
}

# Refuse a handover while an open PR maps to no live worker record and to no hold
# on the outgoing `queue:` line (orphan-pr-check.sh); every orphan is named. An
# unreadable PR list (exit 3) or failed check never refuses (fail-open, no deadlock): it is
# said on stderr and carried into the HANDOFF as orphan_gate_note; only exit 1 refuses.
# Args: outgoing doc.
orphan_gate_note=""
check_no_orphan_pr() {
    local orphans rc=0
    orphan_gate_note=""
    orphans="$(bash "$HERE/../chief-kit/orphan-pr-check.sh" --doc "$1" --repo "${project_dir:-$repo}")" || rc=$?  # swallow-ok: the rc is kept and only the check's exit 1 refuses
    if [ "$rc" -ne 0 ] && [ "$rc" -ne 1 ]; then
        err "orphan-pr check unavailable (rc=$rc): handover not gated"
        orphan_gate_note="orphan-pr check unavailable (rc=$rc): this handover was not gated on unowned open PRs; run orphan-pr-check.sh"
    fi
    [ "$rc" -eq 1 ] || return 0
    err "refusing to hand over: an open PR is unowned (its ticket's worker record reads wrapped or none, or is absent) and no queue: segment holds it:"
    printf '%s\n' "$orphans" | while IFS= read -r line; do err "  $line"; done
    err "  relaunch a worker on it, or give it a | segment holding its PR number or ticket key, the word HELD, a trigger (wake=pr:<n>, wake=done:<KEY> or wake=file:<absolute path>) and resume=<absolute resume doc> (before any ||) on the queue: line of $1, then retry"
    return 1
}

check_silent_workers_acted() {
    local rows
    rows="$(bash "$kit/chief-duty-sweep.sh" --silent-only --doc "$1" 2>/dev/null)" || { err "warning: the silent-worker check could not run on $1: handover not gated on it"; return 0; }  # swallow-ok: said on stderr, and an unreadable check never refuses
    rows="$(printf '%s\n' "$rows" | awk '/^DUTY silent-owed /')"
    [ -n "$rows" ] || return 0
    err "refusing to hand over: a live silent worker has no act recorded in $1:"
    printf '%s\n' "$rows" | sed 's/^/  /' >&2
    err "  check its blocked step against its brief, do it, record it with the SILENT-ACTED bullet named above, and retry"
    return 1
}

check_resume_docs_woken() {
    local rows
    open_notes_read "$(dirname "$1")" "$(must_mirror)"
    rows="$(printf '%s\n' "$OPEN_NOTES_OUT" | bash "$kit/chief-duty-sweep.sh" --resume-only --doc "$1" --workers-from "${1%.md}.fleet.json" --notes /dev/stdin 2>/dev/null)" || { err "warning: the resume-doc check could not run on $1: handover not gated on it"; return 0; }  # swallow-ok: said on stderr, and an unreadable check never refuses
    if grep -q '^DUTY? ' <<< "$rows"; then
        err "warning: the resume-doc check read only part of its inputs ($(printf '%s\n' "$rows" | sed -n 's/^DUTY? //p' | tr '\n' ' ')): handover not gated on them"
    fi
    rows="$(printf '%s\n' "$rows" | awk '/^DUTY resume-unowned /')"
    [ -n "$rows" ] || return 0
    err "refusing to hand over: an open RESUME doc has no live worker, no open PR and no wake in $1:"
    printf '%s\n' "$rows" | sed 's/^/  /' >&2
    err "  relaunch each, or give each key its own pool-disposition: <KEY> hold <what it waits on> wake=pr:<n>|done:<KEY> line in ## Live state, and retry"
    return 1
}

check_owed_ledger() {
    local default_shift_secs=21600 rows shift_secs named
    shift_secs="${OWED_SHIFT_SECS:-$default_shift_secs}"
    case "$shift_secs" in ''|*[!0-9]*) shift_secs=$default_shift_secs ;; esac
    shift_secs=$((10#$shift_secs))
    rows="$(bash "$kit/owe.sh" list --bucket "$1" 2>/dev/null)" || { err "warning: the owed ledger $1/owed.jsonl is unreadable: handover not gated on it"; return 0; }  # swallow-ok: said on stderr, and an unreadable ledger never refuses
    named="$(printf '%s\n' "$rows" | awk -F'\t' -v now="$(date +%s)" -v lim="$shift_secs" '$2 == "ticket" && $4 == "" && now - $3 > lim { printf "  %s (chief %s, %d h): %s\n", $1, $5, (now - $3) / 3600, $6 }')"
    [ -n "$named" ] || return 0
    err "refusing to hand over: a ticket you owe has no key after $(( shift_secs / 3600 )) h:"
    printf '%s\n' "$named" >&2
    err "  file each ticket, then close its row, and retry: bash $kit/owe.sh close --bucket $1 --id <id> --key <KEY>"
    return 1
}

owed_section() {
    local rows id kind epoch key chief text
    [ -s "$1/owed.jsonl" ] || return 0
    printf '## Owed\n\n'
    if ! rows="$(bash "$kit/owe.sh" list --bucket "$1" 2>/dev/null)"; then  # swallow-ok: the branch writes that the ledger could not be read
        printf 'The owed ledger %s/owed.jsonl could not be read: read it yourself before you act (chief-sections/owed.md).\n' "$1"
        return 0
    fi
    [ -n "$rows" ] || { printf 'Every row of %s/owed.jsonl is closed.\n' "$1"; return 0; }
    printf 'Open rows of %s/owed.jsonl; close each with a key, sha or decision id (chief-sections/owed.md):\n\n' "$1"
    # the unit separator, not a tab: read collapses a run of whitespace separators, and the key column may be empty
    while IFS=$'\037' read -r id kind epoch key chief text; do
        printf -- '- %s %s, owed since %s by %s%s: %s\n' "$id" "$kind" "$(date -u -d "@$epoch" +%Y-%m-%dT%H:%MZ 2>/dev/null || printf '%s' "$epoch")" "$chief" "${key:+ (key $key)}" "$text"  # gnu-ok: the chief kit is Linux-only; swallow-ok: an epoch date cannot format prints the epoch itself
    done < <(printf '%s\n' "$rows" | awk -F'\t' -v OFS=$'\037' '{ $1 = $1; print }')
}

# The verbatim quote of every `OPERATOR ... (verbatim): "<quote>"` (or '<quote>')
# Results bullet of a doc, one per line. A quote ends at the first matching
# quote mark not followed by a letter or digit, so an apostrophe inside is kept.
# Args: doc.
verbatim_rulings() {
    awk '
        $0 == "## Results" { f = 1; next }
        f && /^## / { f = 0 }
        f && /^- / {
            i = index($0, "(verbatim):"); if (!i || substr($0, 1, i - 1) !~ /OPERATOR/) next
            rest = substr($0, i + 11); sub(/^[ \t]+/, "", rest); q = substr(rest, 1, 1)
            if (q != "\"" && q != "\047") next
            rest = substr(rest, 2); n = length(rest)
            for (k = 1; k <= n; k++)
                if (substr(rest, k, 1) == q && substr(rest, k + 1, 1) !~ /[A-Za-z0-9]/) { print substr(rest, 1, k - 1); break }
        }' "$1"
}

# Refuse a handover when an operator ruling quoted verbatim in the outgoing
# Results is on neither the outgoing `decisions:` line nor a decisions file
# that line names; every missing ruling is named.
# Args: outgoing doc, outgoing Live state.
check_rulings_recorded() {
    local outgoing="$1" live="$2" line hay q absent=""
    line="$(printf '%s\n' "$live" | sed -n 's/^decisions:[[:space:]]*//p' | head -n 1)"
    hay="$line"$'\n'"$(decisions_files_text "$line" "$(dirname "$outgoing")" 2>/dev/null)" || true  # swallow-ok: no readable decisions file leaves the line itself as the only record
    while IFS= read -r q; do
        [ -n "$q" ] || continue
        case "$hay" in *"$q"*) ;; *) absent="$absent  $q"$'\n' ;; esac
    done < <(verbatim_rulings "$outgoing")
    [ -n "$absent" ] || return 0
    err "refusing to hand over: $outgoing carries operator rulings (verbatim) that the decisions: line does not hold:"
    printf '%s' "$absent" >&2
    err "  add each to the decisions: line, or to the decisions file it names, then retry"
    return 1
}

# The chain order of <doc dir>/focus-chains.json as one line; nothing when the
# file is absent or unreadable.
# Args: dir.
chain_order_line() {
    [ -f "$1/focus-chains.json" ] || return 0
    python3 -c '
import json, sys
names = [c.get("name", "") for c in json.load(open(sys.argv[1], encoding="utf-8"))]
print("Chain order (focus-chains.json): " + "; ".join(n for n in names if n))' "$1/focus-chains.json" 2>/dev/null || true  # swallow-ok: an unreadable chains file leaves the block as the console wrote it
}

# Report the whole-span `<...>` placeholders still in a HANDOFF's facts header
# and start section (the Operator line, the root-sweep locks).
# Args: handoff file.
cap_lines() {
    awk -v max="$1" -v w="$2" -v ptr="$3" '
        NF == 0 { next }
        n < max { if (length($0) > w) { cut++; print substr($0, 1, w) " …" } else print $0 }
        { n++ }
        END { if (n > max) print "… +" (n - max) " more — " ptr; else if (cut) print "… " cut " line(s) cut — " ptr }'
}

report_handoff_placeholders() {
    local left
    # shellcheck disable=SC2016  # the backticks are literal markdown code spans
    left="$(grep -n '`<[^`]*>`' "$1" 2>/dev/null)" || return 0  # swallow-ok: no match (or no file) means no placeholder to report
    err "warning: HANDOFF still has template placeholders ($1):"
    printf '%s\n' "$left" | sed 's/^/  /' >&2
}

# A decisions: line over CHIEF_DECISIONS_SPILL_BYTES (default 4096) is written
# byte for byte to a fresh specs/decisions/chief-decisions-<date>[-N].md under
# <dir>, and a one-line pointer naming it, and every decisions file the line
# names, is printed instead, so the successor's handover still finds each ruling
# verbatim (decisions_kept_verbatim). A failed write prints the line unchanged.
# Args: decisions line, dir, predecessor name.
spill_decisions() {
    local line="$1" dir="$2" from="$3" base rel n=1 bytes names
    bytes="$(printf '%s' "$line" | wc -c | tr -d ' ')"
    [ "$bytes" -gt "${CHIEF_DECISIONS_SPILL_BYTES:-4096}" ] || { printf '%s\n' "$line"; return 0; }
    base="specs/decisions/chief-decisions-$(date +%F)"
    rel="$base.md"
    while [ -e "$dir/$rel" ]; do n=$((n + 1)); rel="$base-$n.md"; done
    if mkdir -p "$dir/specs/decisions" && (set -C; printf '%s\n' "$line" > "$dir/$rel") 2>/dev/null; then
        names="$(printf '%s\n' "$line" | grep -oE 'specs/decisions/(chief|console)-decisions-[0-9-]*\.md' | sort -u | tr '\n' ' ')"
        printf 'decisions: carried verbatim in %s (%s bytes from %s; read it before ruling)%s\n' "$rel" "$bytes" "$from" "${names:+; it names ${names% }}"
    else
        err "warning: could not spill the decisions: line to $dir/$rel; carried it unchanged"
        printf '%s\n' "$line"
    fi
}

# One dated history file per `next` run: what the seeded doc leaves out of its
# queue and tracker lines is appended here byte for byte under a title,
# so the doc stays one Read (decision 645) and nothing is lost. The first call creates
# <dir>/specs/decisions/chief-history-<date>[-N].md and names it in HIST_REL; call it
# directly, never inside $(...), or HIST_REL is lost. A failed write returns 1 and the
# caller seeds the line whole.
# Args: dir, title, text.
HIST_REL=""
hist_file_append() {
    local dir="$1" title="$2" text="$3" base rel n=1
    if [ -z "$HIST_REL" ]; then
        base="specs/decisions/chief-history-$(date +%F)"
        rel="$base.md"
        while [ -e "$dir/$rel" ]; do n=$((n + 1)); rel="$base-$n.md"; done
        { mkdir -p "$dir/specs/decisions" && (set -C; : > "$dir/$rel"); } 2>/dev/null || return 1
        HIST_REL="$rel"
    fi
    printf '## %s\n\n%s\n\n' "$title" "$text" >> "$dir/$HIST_REL" 2>/dev/null
}

# The newest segment of a `queue:` value: everything before the first ` || (<LETTERS>) `,
# ` || (<LETTERS> <time>; ...)` or ` || prior <LETTERS> queue:`, the markers an earlier
# chief's segment starts with. Prints the whole value when it has one segment. Arg: queue value.
queue_newest_segment() {
    printf '%s\n' "$1" | awk '{ if (match($0, / \|\| (\([A-Z][A-Z]?[ )]|prior [A-Z][A-Z]? queue:)/)) print substr($0, 1, RSTART - 1); else print }'
}

queue_older_segments() {
    printf '%s\n' "$1" | awk '{
        s = $0
        while (length(s) > 0) {
            t = substr(s, 2)
            if (match(t, / \|\| (\([A-Z][A-Z]?[ )]|prior [A-Z][A-Z]? queue:)/)) { print substr(s, 1, RSTART); s = substr(s, RSTART + 1) }
            else { print s; s = "" }
        }
    }'
}

queue_segment_owed() {
    local lc
    case "$1" in *HOLD*) return 0 ;; esac
    lc="$(printf '%s' "$1" | tr '[:upper:]' '[:lower:]')"
    case "$lc" in *owed*|*"to file"*) return 0 ;; esac
    return 1
}

# The pinned head of a `tracker:` value: everything before the first ` — older:` or
# ` — was:`, the history tails. The head, which holds the operator sentence of
# decision 286, is returned byte for byte. Arg: tracker value.
tracker_head() {
    printf '%s\n' "$1" | awk '{
        a = index($0, " — older:"); b = index($0, " — was:")
        if (a == 0 || (b > 0 && b < a)) a = b
        if (a > 0) print substr($0, 1, a - 1); else print
    }'
}

rulings_report_paragraph() {
    local rep
    [ -d "$1/specs/decisions" ] || return 0
    rep="$(bash "$kit/rulings-in-force.sh" report --bucket "$1")" || { err "warning: could not read the rulings record report of $1; the successor doc carries none"; return 0; }
    [ -n "$rep" ] || return 0
    # shellcheck disable=SC2016
    printf 'Rulings record report: %s (the first 10 lines of `rulings-in-force.sh report --bucket %s`):\n' "$(printf '%s\n' "$rep" | sed -n '$s/^report: //p')" "$1"
    printf '%s\n' "$rep" | sed '$d' | sed -n '1,10p'
}

# The Current direction block, shortened to an index of one reading line per ruling, with the
# full text of every ruling kept byte for byte in companion files that the line of the
# result beginning "Full original text" names (the successor must read them in its first turn;
# the index alone is not the rulings). Each index line keeps its who, date, decision numbers
# (every one the header names, ranges expanded, and every one the reading names as "decision N"
# or as a bare "NNN:" item) and a one-line reading; the operator quote of a ruling whose
# verbatim file exists under <dir>/specs/decisions is left to that file. A line not marked
# BINDING says so (carry, standing, not marked binding). The reading is cut at a sentence or word so
# the index fits CHIEF_DIRECTION_BUDGET_BYTES (default 12000): the newest 40 lines get
# twice the share of the older ones, at least 40 bytes (80 for the newest). A line of another
# shape keeps its start, at least 100 bytes. A line directly under an OPERATOR or CHIEF line (no
# blank line between) belongs to that ruling: it joins the ruling's reading, its decision numbers
# are listed with the ruling's, and the companions keep it directly under its head. A line an earlier run already shortened stays as
# it is but counts against the budget; its full text is carried forward from the companion
# files the earlier note names. The companions are specs/decisions/chief-direction-<date>[-N]-pK.md,
# each under CHIEF_DIRECTION_PART_BYTES (default 48000, so one Read takes it whole). Returns 1
# and prints nothing when no line was shortened, 2 when a companion could not be written.
# Args: block (stdin), dir, date.
compress_direction() {
    python3 -I -c '
import glob, os, re, sys
bucket, budget, partmax, today = sys.argv[1], int(sys.argv[2]), int(sys.argv[3]), sys.argv[4]
HEAD = re.compile(r"^((?:OPERATOR|CHIEF)[^(]*?) \(([^()]*(?:\{[^{}]*\}[^()]*)*)\)[.:]?\s*(.*)$")
DONE = re.compile(r"^(?:(?:OPERATOR|CHIEF)(?:[^:(]|(?<=\d):(?=\d))*(?:, decisions? \d[\d, ]*)?(?: \((?:carry|standing|not marked binding)\))?: |Full original text)")
NOTE = re.compile(r"^Full original text")
QUOTE = re.compile(r"Verbatim[^:\"\x27]{0,40}:\s*(\"[^\"]*\"|\x27[^\x27]*\x27)\.?\s*")
LISTP = re.compile(r"\bdecisions?\s+(\d+(?:\s*(?:,\s*and|,|and|to|-|–)\s*\d+)*)", re.I)
INDEXP = "Rulings in force ("
def expand(s):
    res, toks, i = [], re.findall(r"\d+|to|-|–", s), 0
    while i < len(toks):
        if toks[i].isdigit():
            if i + 2 < len(toks) and toks[i + 1] in ("to", "-", "–") and toks[i + 2].isdigit():
                a, b = int(toks[i]), int(toks[i + 2])
                res += list(range(a, b + 1)) if a <= b and b - a <= 50 else [a, b]
                i += 3
                continue
            res.append(int(toks[i]))
        i += 1
    return res
def numbers(par):
    out = []
    for m in LISTP.finditer(par):
        for n in expand(m.group(1)):
            if n not in out: out.append(n)
    return out
BODYN = re.compile(r"(?<![\w/.:#-])(\d{3})(?::\s|, verbatim in specs/)")
def body_numbers(t):
    out = numbers(t)
    for m in BODYN.finditer(t):
        n = int(m.group(1))
        if n not in out: out.append(n)
    return out
def resolvable(n):
    return bool(glob.glob(os.path.join(bucket, "specs/decisions/verbatim-decision-%d-*" % n)))
src = sys.stdin.read().split("\n")
def headed(l):
    return l.startswith(("OPERATOR ", "CHIEF ")) or bool(DONE.match(l))
units, index, i, para = [], set(), 0, False
while i < len(src):
    para = bool(src[i].strip()) and (para or src[i].startswith(INDEXP))
    if para and not src[i].startswith(("OPERATOR ", "CHIEF ")):
        index.add(len(units))
    u = [src[i]]; i += 1
    if u[0].strip() and not u[0].startswith(">") and not DONE.match(u[0]) and u[0].startswith(("OPERATOR ", "CHIEF ")):
        while not para and i < len(src) and src[i].strip() and not src[i].startswith((">", INDEXP)) and not headed(src[i]):
            u.append(src[i]); i += 1
    units.append(u)
rows = []
for ui, u in enumerate(units):
    ln = u[0]
    cont = " / ".join(x.strip() for x in u[1:])
    whole = "\n".join(u)
    if not ln.strip() or ln.startswith(">") or DONE.match(ln) or ui in index:
        rows.append((ln, None, ln)); continue
    m = HEAD.match(ln) if ln.startswith(("OPERATOR ", "CHIEF ")) else None
    if m:
        par = m.group(2)
        nums = numbers(par)
        ok = bool(nums) and len(nums) <= 12 and all(resolvable(n) for n in nums)
        reading = m.group(3)
        if ok: reading = QUOTE.sub("", reading, count=1)
        reading = reading.strip().lstrip(" ;:,.").strip()
        if cont: reading = (reading + " / " + cont) if reading else cont
        head = m.group(1)
        shown = nums + [x for x in body_numbers(m.group(3) + " " + cont) if x not in nums]
        if shown: head += (", decisions " + ", ".join(map(str, shown))) if len(shown) > 1 else ", decision %d" % shown[0]
        if "BINDING" not in par:
            head += " (carry)" if "carry" in par else " (standing)" if ("STANDING" in par or "STANDING" in reading) else " (not marked binding)"
        rows.append((whole, head + ": ", reading or "verbatim only"))
    else:
        rows.append((whole, "", ln + (" / " + cont if cont else "")))
short = [r for r in rows if r[1] is not None]
n = len(short)
fixed = sum(len(r[1].encode()) for r in short) + sum(len(r[0].encode()) for r in rows if r[1] is None and r[0].strip() and not r[0].startswith(">") and not NOTE.match(r[0]))
base = max(40, (budget - fixed) // max(n + min(n, 40), 1))
def cut(t, cap):
    if len(t.encode()) <= cap: return t
    t = t.encode()[:cap].decode("utf-8", "ignore")
    s = max(t.rfind(". "), t.rfind("; "))
    t = t[:s + 1] if s >= cap // 2 else (t.rsplit(" ", 1)[0] if " " in t else t)
    return t.rstrip(",;: ") + " …"
out, changed, k = [], 0, 0
for ln, head, reading in rows:
    if head is None:
        if not NOTE.match(ln): out.append(ln)
        continue
    cap = base * 2 if k < 40 else base
    k += 1
    line = head + cut(reading, cap) if head else cut(reading, max(cap * 2, 100))
    if line != ln: changed += 1
    out.append(line)
if not changed: sys.exit(1)
prior = []
for ln in src:
    if NOTE.match(ln):
        for rel in re.findall(r"specs/decisions/chief-direction-[A-Za-z0-9._-]+\.md", ln):
            try:
                body = open(os.path.join(bucket, rel), encoding="utf-8").read().split("\n")
            except OSError:
                sys.stderr.write("warning: could not read the earlier direction companion %s; the Current direction is carried as it is, with its pointer\n" % rel)
                sys.exit(2)
            for blk in "\n".join(body).split("\n\n"):
                us = [b for b in blk.split("\n") if b.strip() and not b.startswith("# Current direction, full text")]
                if us and us not in prior: prior.append(us)
full = list(prior)
for u in units:
    if not u[0].strip() or u[0].startswith(">") or NOTE.match(u[0]) or DONE.match(u[0]): continue
    if u not in full: full.append(u)
parts, cur, size = [], [], 160
for u in full:
    need = sum(len(x.encode()) + 1 for x in u) + 1
    if cur and size + need > partmax:
        parts.append(cur); cur, size = [], 160
    cur.append(u); size += need
if cur: parts.append(cur)
stem = "specs/decisions/chief-direction-" + today
suffix, names = "", []
try:
    os.makedirs(os.path.join(bucket, "specs", "decisions"), exist_ok=True)
    i = 1
    while glob.glob(os.path.join(bucket, stem + suffix + "-p[0-9]*.md")):
        i += 1; suffix = "-%d" % i
    for j, p in enumerate(parts, 1):
        rel = "%s%s-p%d.md" % (stem, suffix, j)
        with open(os.path.join(bucket, rel), "x", encoding="utf-8") as f:
            f.write("# Current direction, full text (part %d of %d), byte for byte, written by chief.sh next\n\n%s\n" % (j, len(parts), "\n\n".join("\n".join(u) for u in p)))
        names.append(rel)
except OSError as e:
    sys.stderr.write("warning: could not write the direction companion files: %s\n" % e)
    sys.exit(2)
note = "Full original text of every ruling below, byte for byte, is in %d file%s under the bucket (%s). READ ALL OF THEM in your first turn, in the same batch as this document: the lines below are one-line readings and a clause cut from a reading is in them. The operator words of a numbered ruling: specs/decisions/verbatim-decision-<N>-*.txt. Every line headed OPERATOR or CHIEF, with the lines directly under it, is BINDING unless it says otherwise; any other line is context, not a ruling." % (len(names), "" if len(names) == 1 else "s", " ".join(names))
sys.stdout.write(note + "\n\n" + "\n".join(out))
' "$1" "${CHIEF_DIRECTION_BUDGET_BYTES:-12000}" "${CHIEF_DIRECTION_PART_BYTES:-48000}" "$2"
}

# Match the Jira CLI's declaration root, never the chief's arbitrary --bucket.
# Ambiguous or invalid names stay unseeded; tick/doctor report the disabled wiring.
declared_release_line() {
    [ -z "$project_dir" ] || return 0
    local release_root="${HIMMEL_RELEASE_STATE_DIR:-$root/$slug/${repo##*/}/release}" path name="" count=0
    for path in "$release_root"/*/release.json; do
        [ -f "$path" ] || continue
        count=$((count + 1))
        name="${path%/release.json}"; name="${name##*/}"
    done
    [ "$count" -eq 1 ] || return 0
    case "$name" in ''|*[!A-Za-z0-9._-]*|[!A-Za-z0-9]*) return 0 ;; esac
    printf 'release: %s\n' "$name"
}

# The shift-spanning Live-state lines `next` copies verbatim into the
# successor doc; `epics:` and `decisions:` fall back to `none`, and an
# oversize `decisions:` line is spilled (spill_decisions).
# Args: live state, successor doc dir, predecessor name.
carried_live_state() {
    local live="$1" field line
    for field in epics decisions priority versions tracker-plan release rm focus-version focus-plan; do
        line="$(grep -m 1 "^$field:" <<< "$live")" || line=""
        case "$field" in
            epics|decisions) [ -n "$line" ] || line="$field: none" ;;
            release) [ -n "$line" ] || line="$(declared_release_line)" ;;
        esac
        [ "$field" != decisions ] || line="$(spill_decisions "$line" "$2" "$3")"
        [ -z "$line" ] || printf '%s\n' "$line"
    done
}

# The predecessor doc's `residual-must <KEY>` rulings, each once, as bare lines
# without the `- HH:MM` bullet prefix. next-dispatchable.sh reads them from the
# chief doc, and the successor starts without the predecessor's Results.
# Arg: predecessor doc.
carried_residual_must() {
    sed -nE 's/^[[:space:]]*([-*][[:space:]]+)?([0-9]{1,2}:[0-9]{2}[[:space:]]+)?(residual-must[[:space:]]+(HIMMEL-)?[0-9]{3,5}([^0-9].*)?)$/\3/p' "$1" | awk '!seen[$0]++'
}

# One per-shift Live-state field of the predecessor, without its `<field>:`
# prefix: for `workers:`, the whole block tick.sh reads (the wrapped lines up to
# a blank, `word:`, list-marker, `>` or `#` line). Absent field -> empty.
seeded_live_field() {
    printf '%s\n' "$1" | awk -v k="$2:" -v block="$({ [ "$2" = legs ] || [ "$2" = workers ]; } && echo 1)" '
        !f && !done && index($0, k) == 1 { f = 1; sub(/^[^:]*:[[:space:]]*/, ""); print; if (!block) { f = 0; done = 1 } next }
        f && (/^[[:space:]]*$/ || /^[A-Za-z][A-Za-z ]*:/ || /^[[:space:]]*([-*+]|[0-9]+[.)])[[:space:]]/ || /^[[:space:]]*[>#]/) { f = 0; done = 1; next }
        f { print }
    '
}

# shellcheck disable=SC2016  # the backticks in the span pattern are literal
entry_re='^`[A-Za-z0-9_.-]+:[^`:[:space:]]+:[^`:[:space:]]+:[^`:[:space:]]+`$'

# The `workers:` block `next` seeds: the worker spans whose label or doc stem the
# successor's fleet manifest still lists (a wrapped worker is off it), plus each
# `pool-disposition:` line, which the tick reads. The shift prose and the spans of
# wrapped workers are left out. A span of an open worker is kept even when it is
# malformed, so the tick reads MALFORMED rather than DRIFT. A manifest that is
# absent, unreadable or holds a row with no label leaves the block whole: the open
# set is then unknown.
# Args: workers block (as seeded_live_field prints it), manifest.
open_legs_block() {
    local block="$1" manifest="$2" names spans="" span label pools seen=0 NL=$'\n'
    [ -f "$manifest" ] || { printf '%s\n' "$block"; return 0; }
    # a row with no label cannot be matched to its span: the open set is unknown, so the block stays whole
    names="$(jq -r "$JQ_W"'if any(W[]; (.label // "") == "") then error("row without a label") else W[] | .label, ((.doc // "") | split("/") | last | sub("\\.md$"; "")) end' "$manifest" 2>/dev/null)" \
        || { printf '%s\n' "$block"; return 0; }
    # shellcheck disable=SC2016
    while IFS= read -r span; do
        [ -n "$span" ] || continue
        label="${span#\`}"; label="${label%%:*}"
        case "$NL$names$NL" in *"$NL$label$NL"*) spans="$spans$span "; seen=1 ;; esac
        if [[ "$span" =~ $entry_re ]]; then seen=1; fi
    done < <(printf '%s\n' "$block" | grep -oE '`[A-Za-z0-9_.-]+:[^`[:space:]]*`')
    [ "$seen" -eq 1 ] || { printf '%s\n' "$block"; return 0; }  # no worker span (a placeholder or `none`): nothing to trim
    pools="$(printf '%s\n' "$block" | grep '^pool-disposition:')" || pools=""  # swallow-ok: no pool-disposition line is the common case
    printf '%s\n' "${spans:-none }" | sed 's/ $//'
    [ -z "$pools" ] || printf '%s\n' "$pools"
}

# The `last GO:` value without the chain of prior GOs: everything from the first
# `prior <pr>`, `prior \`<pr>:<sha>\`` or `(prior ...` on, and everything from the
# second `<pr>:<sha>` item on (items are joined by "; `").
# Args: last GO value.
latest_go_only() {
    local v
    v="$(printf '%s\n' "$1" | sed -E 's/(, | )?\(?prior [`0-9#].*$//')"
    printf '%s\n' "${v%%"; \`"*}"
}

worker_lock_state() {
    local rc=0
    [ "$1" != "${CHIEF_LOCK_STATE_TEST_UNKNOWN:-}" ] || { echo unknown; return 0; }
    HANDOVER_DIR="$root" bash "$repo/scripts/handover/queue-lock.sh" status "$1" >/dev/null 2>&1 || rc=$?
    case "$rc" in 0) echo free ;; 11|12) echo held ;; *) echo unknown ;; esac
}

live_worker_rows() {
    local pdoc pdir manifest="${1%.md}.fleet.json" lockdir ldoc sess label pid seen="" NL=$'\n' sessions="" cand="" rows="" row cdoc
    pdoc="$(_arm_realpath "$1")"
    pdir="$(_arm_realpath "$2")"
    for lockdir in "$root"/.locks/queue/*.lock; do
        [ -f "$lockdir/owner.json" ] || continue
        # swallow-ok: an unreadable owner file lists no session, the worker is still listed with unknown-lock
        row="$(jq -r '[.handover // "", .session // ""] | @tsv' "$lockdir/owner.json" 2>/dev/null)" || row=""
        sessions="$sessions$row$NL"
    done
    if [ -f "$manifest" ]; then
        # swallow-ok: an unreadable manifest lists no manifest row; the lock sweep still names the held workers
        cand="$(jq -r "$JQ_W"'W[]? | objects | select(.lockless != true) | [.label // "-", .doc // ""] | @tsv' "$manifest" 2>/dev/null)" || cand=""
    fi
    while IFS=$'\t' read -r ldoc sess; do
        [ -n "$ldoc" ] || continue
        case "${ldoc##*/}" in *-nextleg-*|*-HANDOFF.md) continue ;; esac
        [ -f "$ldoc" ] || continue
        cdoc="$(_arm_realpath "$ldoc")"
        [ "$cdoc" != "$pdoc" ] && [ "$(dirname "$cdoc")" = "$pdir" ] || continue
        cand="$cand$NL-	$ldoc"
    done <<EOF
$sessions
EOF
    while IFS=$'\t' read -r label ldoc; do
        [ -n "$ldoc" ] || continue
        case "$NL$seen$NL" in *"$NL$ldoc$NL"*) continue ;; esac
        seen="$seen$ldoc$NL"
        [ "$(worker_lock_state "$ldoc")" != free ] || continue
        { [ -n "$label" ] && [ "$label" != - ]; } || label="$(worker_label "$ldoc")"
        sess="$(printf '%s\n' "$sessions" | awk -F'\t' -v d="$ldoc" '$1 == d { print $2; exit }')"
        [ -n "$sess" ] || sess="unknown-lock"
        sess="$(printf '%s' "$sess" | tr -c 'A-Za-z0-9_.-' '_')"
        pid=0
        if [[ "$sess" =~ pid([0-9]+)$ ]]; then pid="${BASH_REMATCH[1]}"; fi
        rows="$rows$label	$ldoc	$sess	$pid$NL"
    done <<EOF
$cand
EOF
    printf '%s' "$rows"
}

worker_ever_relayed() {
    local rc=0
    awk '/^## Results/ { r = 1 } r && /SUCCESSION accepted/ { f = 1; exit } END { exit !f }' "$1" 2>/dev/null || rc=$?
    [ "$rc" -ne 1 ]
}

label_spans() {
    # shellcheck disable=SC2016  # the backticks are literal span delimiters
    printf '%s\n' "$1" | grep -oE '`[A-Za-z0-9_.-]+:[^`[:space:]]*`' | grep -F -- "\`$2:" || :
}

brief_seed_tokens() (
    letter="$1"; shift
    # shellcheck source=/dev/null
    . "$repo/scripts/handover/chief-kit/go-deliver.sh" || exit 1
    for doc in "$@"; do
        read_out="$(gd_brief_token "$doc" && printf '/ok' || printf '/no')"
        case "$read_out" in
            */ok) token="${read_out%/ok}"; token="${token%$'\n'}" ;;
            */no) continue ;;
            *) exit 1 ;;
        esac
        gd_token_usable "$token" || continue
        case "$token" in "$letter"-*) continue ;; esac
        printf '%s\t%s\n' "$doc" "$token"
    done
    echo '#end'
)

# The nonces are the chief's: never read from the manifest, or from the token record, whose values the chief's key
# derives. A live worker with no span, or a well-formed NONCE-UNKNOWN span, gets @record when worker-token.sh gen reads
# state=ok, else its brief's RETASK token, which the chief wrote, when its doc records no SUCCESSION accepted.
record_usable() {
    local out
    out="$(HANDOVER_DIR="$root" bash "$HERE/../chief-kit/worker-token.sh" gen "$1" 2>/dev/null)" || return 1  # swallow-ok: any state but ok keeps today's NONCE-UNKNOWN or brief seed
    case "$out" in *" state=ok") return 0 ;; esac
    return 1
}
carry_live_workers() {
    local block="$1" rows="$2" whole="$3" letter="$4" label ldoc sess pid span spans where add="" first rest out="" token i
    local p_label=() p_doc=() p_span=() p_where=() p_seed=() p_rec=() seed_docs=()
    while IFS=$'\t' read -r label ldoc sess pid; do
        [ -n "$label" ] || continue
        case " ${CHIEF_SEED_TEST_DROP:-} " in *" $label "*) continue ;; esac
        case "$block" in
            *"\`$label:"*) where=block; spans="$(label_spans "$block" "$label")" ;;
            *)
                where=add; spans="$(label_spans "$whole" "$label")"
                [ -n "$spans" ] || { where=new; spans="\`$label:NONCE-UNKNOWN:$sess:$pid\`"; } ;;
        esac
        span="${spans%%$'\n'*}"
        i=${#p_label[@]}
        p_label[i]="$label"; p_doc[i]="$ldoc"; p_span[i]="$span"; p_where[i]="$where"; p_seed[i]=0; p_rec[i]=0
        [ "$spans" = "$span" ] && [[ "$span" =~ $entry_re ]] && [[ "$span" == "\`$label:NONCE-UNKNOWN:"* ]] || continue
        [ "$where" = new ] || [ "$(printf '%s\n' "$rows" | cut -f1 | grep -cxF -- "$label")" -eq 1 ] || continue
        if record_usable "$ldoc"; then p_rec[i]=1; continue; fi
        [ "$(worker_lock_state "$ldoc")" = held ] || continue
        if [ ! -r "$ldoc" ]; then
            printf 'next: %s kept NONCE-UNKNOWN: its doc could not be read\n' "$label" >&2
        elif worker_ever_relayed "$ldoc"; then
            printf 'next: %s kept NONCE-UNKNOWN: its doc records a SUCCESSION accepted\n' "$label" >&2
        else
            p_seed[i]=1; seed_docs+=("$ldoc")
        fi
    done <<EOF
$rows
EOF
    if [ "${#seed_docs[@]}" -gt 0 ]; then
        if ! out="$(brief_seed_tokens "$letter" "${seed_docs[@]}" </dev/null 2>/dev/null)" || [ "${out##*$'\n'}" != "#end" ]; then  # swallow-ok: library stderr could name a token; the failure is warned below
            out=""
            printf 'next: warning: go-deliver.sh failed; workers without a usable span are carried as NONCE-UNKNOWN\n' >&2
        fi
    fi
    for ((i = 0; i < ${#p_label[@]}; i++)); do
        label="${p_label[i]}"; span="${p_span[i]}"; token=""
        if [ "${p_rec[i]}" -eq 1 ]; then
            token=@record
        elif [ "${p_seed[i]}" -eq 1 ]; then
            token="$(printf '%s\n' "$out" | SEED_DOC="${p_doc[i]}" awk -F'\t' '$1 == ENVIRON["SEED_DOC"] { print $2; exit }')"
        fi
        if [ -n "$token" ]; then
            span="\`$label:$token:${span#"\`$label:NONCE-UNKNOWN:"}"
            [ "${p_where[i]}" != block ] || block="${block%%"${p_span[i]}"*}$span${block#*"${p_span[i]}"}"
            if [ "${p_rec[i]}" -eq 1 ]; then
                printf 'next: %s reads its token from the token record (@record)\n' "$label" >&2
            else
                printf "next: seeded %s from its brief's RETASK line\n" "$label" >&2
            fi
        fi
        case "${p_where[i]}:$add" in block:* | add:*"$span "*) ;; *) add="$add$span " ;; esac
    done
    [ -n "$add" ] || { printf '%s\n' "$block"; return 0; }
    add="${add% }"
    first="$(printf '%s\n' "$block" | sed -n 1p)"
    rest="$(printf '%s\n' "$block" | sed 1d)"
    case "$first" in ""|none|"none "*|"<"*) first="$add" ;; *) first="$first $add" ;; esac
    printf '%s\n' "$first"
    [ -z "$rest" ] || printf '%s\n' "$rest"
}

check_workers_carried() {
    local live label named="" ldoc sess pid
    live="$(awk '$0 == "## Live state" { f = 1; next } f && /^## / { exit } f' "$1")"
    live="$(seeded_live_field "$live" workers)"
    while IFS=$'\t' read -r label ldoc sess pid; do
        [ -n "$label" ] || continue
        # shellcheck disable=SC2016  # the backticks are literal span delimiters
        case "$live" in *'`'"$label:"*) ;; *) named="$named  $label ${ldoc##*/}"$'\n' ;; esac
    done <<EOF
$2
EOF
    [ -n "$named" ] || return 0
    err "refusing to hand over: the successor's workers: line in $1 drops these live workers (each holds a queue lock):"
    printf '%s' "$named" >&2
    return 1
}

launches_in_flight() {
    local m="$1"
    if [ -f "$m" ]; then
        jq -r "$JQ_W"'W[]? | objects | select((.attempt | type) == "object" and .attempt.phase == "pending") | "attempt pending: \(.label // "-") \(.doc // "")"' "$m" || return 2
    fi
    # swallow-ok: no ps listing names no launcher; the pending-attempt rows above still count
    ps -eo pid=,args= 2>/dev/null | awk -v m="$m" -v b="${m##*/}" '
        index($0, "headed-arm-worker.sh") {
            for (i = 2; i < NF; i++) if ($i == "--fleet") {
                f = $(i + 1); gsub(/["\047]/, "", f); n = f; sub(/.*\//, "", n)
                if (f == m || n == b) { print "launcher pid " $1 ": --fleet " f; break }
            }
        }' || true
}

wait_launches_settled() {
    local waited=0 limit="${CHIEF_NEXT_LAUNCH_WAIT:-300}" busy unreadable="refusing to hand over: cannot read the fleet manifest $1; repair or restore it, then run next again"
    busy="$(launches_in_flight "$1")" || { err "$unreadable"; return 1; }
    [ -n "$busy" ] || return 0
    err "waiting up to ${limit}s for launches still writing to $1"
    while [ -n "$busy" ] && [ "$waited" -lt "$limit" ]; do
        sleep 1
        waited=$((waited + 1))
        busy="$(launches_in_flight "$1")" || { err "$unreadable"; return 1; }
    done
    [ -n "$busy" ] || return 0
    err "refusing to hand over: these launches still write to $1 after ${limit}s; let them finish (a dead launcher's attempt is settled by hand, see the fleet-manifest.sh header), then run next again:"
    printf '  %s\n' "$busy" >&2
    return 1
}

dead_manifest_rows() {
    local label ldoc rows st
    [ -f "$1" ] || return 0
    # swallow-ok: an unreadable manifest retires nothing
    rows="$(jq -r "$JQ_W"'W[]? | objects | select(.lockless != true and .registration != "pending" and (.attempt == null)) | [.label // "-", .doc // ""] | @tsv' "$1" 2>/dev/null)" || return 0
    while IFS=$'\t' read -r label ldoc; do
        [ -n "$ldoc" ] || continue
        [ "$(worker_lock_state "$ldoc")" = free ] || continue
        st="$(worker_tail_status "$ldoc")"
        [ -n "$st" ] || continue
        [ "$st" = WRAPPED ] || [ -z "$(worker_actionable_bullet "$ldoc")" ] || continue
        printf '%s\t%s\n' "$label" "$ldoc"
    done <<EOF
$rows
EOF
}

retire_manifest_rows() {
    local label ldoc
    [ -f "$1" ] || return 0
    while IFS=$'\t' read -r label ldoc; do
        [ -n "$ldoc" ] || continue
        [ "$(worker_lock_state "$ldoc")" = free ] || continue
        bash "$kit/fleet-manifest.sh" remove "$1" "$ldoc" >/dev/null 2>&1 || err "warning: could not retire the dead row $label ($ldoc) from $1"
    done <<EOF
$2
EOF
}

move_manifest_rows() {
    local pred="$1" staged="$2" succ="$3" docs="$4" moved="${1%.json}.moved.json" ldoc
    local gone=()
    while IFS= read -r ldoc; do
        [ -z "$ldoc" ] || gone+=("$ldoc")
    done <<EOF
$docs
EOF
    local pend="$moved.pending" old="$moved" prior="$moved.pending" out
    if [ "${#gone[@]}" -gt 0 ] || [ -f "$pend" ]; then
        [ -f "$old" ] || old=/dev/null
        [ -f "$prior" ] || prior=/dev/null
        if ! { jq --arg d "$docs" --slurpfile q "$prior" "$JQ_W"'($d | split("\n")) as $c | [W[] | objects | select(.doc as $x | any($c[]; . == $x))] as $n | {schema: 1, workers: ($n + [($q[0].workers // [])[] | select(.doc as $x | any($n[]; .doc == $x) | not)])}' "$pred" > "$pend.tmp" \
            && mv -f "$pend.tmp" "$pend" \
            && jq --slurpfile o "$old" '.workers as $n | .workers = $n + [($o[0].workers // [])[] | select(.doc as $x | any($n[]; .doc == $x) | not)]' "$pend" > "$moved.tmp" \
            && mv -f "$moved.tmp" "$moved" \
            && out="$(jq --arg d "$docs" --slurpfile n "$pend" 'def resume: sub("\\.md$"; "-RESUME.md");
                ($d | split("\n")) as $c | $n[0].workers as $p
                | .workers = [(.workers // .legs)[] | . as $r
                    | if type != "object" then $r
                      else ($r.doc | resume) as $o
                      | (first($p[] | select(.doc == $r.doc))
                         // (if any($c[]; . == $r.doc) then empty
                             elif any($c[]; . == $o) then (if any($p[]; .doc == $o) then $r else empty end)
                             else $r end))
                      end]
                | [.workers[] | objects | .doc] as $s
                | .workers += [$p[] | .doc as $x | select((any($c[]; . == $x) or any($s[]; . == $x or resume == $x)) | not)]
                | del(.legs)' "$staged")" \
            && printf '%s\n' "$out" > "$staged"; }; then
            rm -f "$pend.tmp" "$moved.tmp"
            err "could not save the outgoing rows of $pred to $moved; nothing was moved"
            return 1
        fi
        repoint_resume_rows "$staged"
        [ "${#gone[@]}" -eq 0 ] || bash "$kit/fleet-manifest.sh" remove "$pred" "${gone[@]}" >/dev/null \
            || {
                drop_listed_rows "$moved" "$pred" || err "warning: could not clear $moved of the rows $pred still lists"
                if drop_listed_rows "$pend" "$pred" && jq -e '.workers == []' "$pend" >/dev/null; then rm -f "$pend"; fi
                err "could not remove the carried rows from $pred; nothing was moved"
                return 1
            }
    fi
    if [ ! -d "$succ" ] && mv -f "$staged" "$succ"; then rm -f "$pend"; return 0; fi
    err "could not write the successor's manifest $succ"
    [ -f "$pend" ] || return 1
    if ! restore_manifest_rows "$pred" "$pend"; then
        err "could not put the rows back into $pred: they are in $pend"
    elif ! { drop_listed_rows "$moved" "$pend" && rm -f "$pend"; }; then
        err "put the rows back into $pred, but could not clear them from $moved and $pend"
    fi
    return 1
}

drop_listed_rows() {
    local out
    out="$(jq --slurpfile l "$2" '($l[0].workers // $l[0].legs // [] | map(.doc?)) as $has | .workers |= map(select(.doc as $x | any($has[]; . == $x) | not))' "$1")" \
        && printf '%s\n' "$out" > "$1.tmp" && mv -f "$1.tmp" "$1"
}

restore_manifest_rows() (
    # prim-ok: the manifest writers' own bounded lock on fd 9
    exec 9>>"$1.lock" && flock -x -w 30 9 || exit 1
    jq --slurpfile m "$2" '(.workers // []) as $cur | .workers = [$m[0].workers[] | select(.doc as $x | any($cur[]; .doc == $x) | not)] + $cur' "$1" > "$1.restore" \
        && mv -f "$1.restore" "$1"
)

open_notes_age_text() {
    local at="$1" t now secs
    t="$(date -u -d "$at" +%s 2>/dev/null)" || t="$(date -u -j -f '%Y-%m-%dT%H:%M:%SZ' "$at" +%s 2>/dev/null)" || t=""  # swallow-ok: an unparseable date reads as an unknown age, said below
    [ -n "$t" ] || { printf 'age unknown'; return 0; }
    now="$(date +%s)"; secs=$((now - t)); [ "$secs" -ge 0 ] || secs=0
    if [ "$secs" -lt 3600 ]; then printf '%s min' "$((secs / 60))"
    elif [ "$secs" -lt 172800 ]; then printf '%s h' "$((secs / 3600))"
    else printf '%s d' "$((secs / 86400))"; fi
}

must_mirror() {
    local mirror="${NEXT_DISPATCH_MIRROR:-}"
    [ -n "$mirror" ] || mirror="$(JIRA_PROJECT_KEY="${JIRA_PROJECT_KEY:-HIMMEL}" bash -c '. "$1" && jira_mirror_dir' _ "$HERE/../../lib/jira-project.sh" 2>/dev/null)" || mirror=""  # swallow-ok: no mirror lists no operator-directed row
    printf '%s' "$mirror"
}

OPEN_NOTES_KEY="" OPEN_NOTES_OUT=""
open_notes_read() {
    local tb
    [ "$OPEN_NOTES_KEY" != "$1|$2" ] || return 0
    if [ "${HIMMEL_TEST_FIXTURE:-}" = 1 ] && [ -n "${CHIEF_OPEN_NOTES:-}" ]; then
        OPEN_NOTES_OUT="$(bash "$CHIEF_OPEN_NOTES" 2>/dev/null)" || :  # swallow-ok: a failed read is judged by its trailer
    else
        tb="$(bash -c '. "$1" >/dev/null 2>&1; printf %s "$_TIMEOUT_BIN"' _ "$HERE/../../lib/timeout-bin.sh" 2>/dev/null)" || tb=""  # swallow-ok: no timeout binary = an unbounded run
        OPEN_NOTES_OUT="$(${tb:+"$tb" -k 3 90} bash "$kit/open-resume-notes.sh" --bucket "$1" --mirror "$2" 2>/dev/null)" || :  # swallow-ok: a failed read is judged by its trailer
    fi
    OPEN_NOTES_KEY="$1|$2"
}

# shellcheck disable=SC2016  # the backticks are literal markdown code spans
must_open_notes_rows() {
    local pdir="$1" mirror="$2" cap="$3" on_out="" last ntr nrows urows verdict="" reasons="" hidden=0 clause cmd tag key path at st orig rest label marker total=0 tab
    local trailer_re='^# open-notes: (complete|incomplete [^ ]+) n=([0-9]+) unverified=([0-9]+) merge_hidden=([0-9]+) mirror_cursor_age_min=([0-9]+|-)$'
    tab="$(printf '\t')"
    cmd="bash $(printf '%q' "$kit/open-resume-notes.sh") --bucket $(printf '%q' "$pdir") --mirror $(printf '%q' "$mirror")"
    open_notes_read "$pdir" "$mirror"
    on_out="$OPEN_NOTES_OUT"
    last="${on_out##*$'\n'}"
    ntr="$(printf '%s\n' "$on_out" | grep -c '^# open-notes:')" || ntr=0  # swallow-ok: grep -c exits 1 on a count of 0
    nrows="$(printf '%s\n' "$on_out" | grep -c "^NOTE$tab")" || nrows=0  # swallow-ok: grep -c exits 1 on a count of 0
    urows="$(printf '%s\n' "$on_out" | grep -c "^UNVERIFIED$tab")" || urows=0  # swallow-ok: grep -c exits 1 on a count of 0
    if [ "$ntr" -eq 0 ]; then
        verdict="no-trailer"
    elif [ "$ntr" -ne 1 ] || ! [[ "$last" =~ $trailer_re ]] || [ "${BASH_REMATCH[2]}" != "$nrows" ] || [ "${BASH_REMATCH[3]}" != "$urows" ]; then
        verdict="bad-trailer"
    else
        hidden="${BASH_REMATCH[4]}"
        case "${BASH_REMATCH[1]}" in incomplete\ *) reasons="${BASH_REMATCH[1]#incomplete }" ;; esac
    fi
    [ -z "$verdict" ] || reasons="$verdict"
    if [ -n "$reasons" ]; then
        clause=""
        case ",$reasons," in
            *,locks-unknown,*|*,events-unreadable,*|*,merges-partial,*|*,deadline,*|*,mirror-stale,*|*,internal-error,*|*,no-trailer,*|*,bad-trailer,*)
                clause=" and listed notes may be held or superseded: do not relaunch until a complete read" ;;
        esac
        printf -- '- RESUME docs incomplete (%s): some open notes may be missing%s; re-run: %s%s\n' "$reasons" "$clause" "$cmd" "$([ "$hidden" -le 0 ] || printf ' (merge_hidden=%s)' "$hidden")"
    fi
    while IFS=$'\t' read -r tag key path at rest; do
        [ "$tag" = UNVERIFIED ] || continue
        printf -- '- RESUME doc `%s`: ticket %s not checked (%s), check before relaunch\n' "$path" "$key" "${rest#reason=}"
    done <<EOF_UNV
$on_out
EOF_UNV
    while IFS=$'\t' read -r tag key path at st orig; do
        [ "$tag" = NOTE ] || continue
        total=$((total + 1))
        [ "$total" -le "$cap" ] || continue
        label="$(worker_label "$path")"
        orig="${orig#orig=}"
        if [ -n "$orig" ] && [ "$orig" != - ]; then marker="$(worker_tail_status "$orig")"; else marker="$(worker_tail_status "$path")"; fi
        printf -- '- RESUME doc `%s`: %s, last marker %s, open %s\n' "$path" "$label" "${marker:-none}" "$(open_notes_age_text "$at")"
    done <<EOF_NOTES
$on_out
EOF_NOTES
    [ "$total" -le "$cap" ] || printf -- '- +%s more open RESUME docs: list them with %s%s\n' "$((total - cap))" "$cmd" "$([ "$hidden" -le 0 ] || printf ' (merge_hidden=%s)' "$hidden")"
}

OPERATOR_DIRECTED_KEYS=""
must_disposition_section() {
    local pdoc="$1" pdir="$2" live="$3" dead="$4" smanifest="$5" rmanifest="${6:-$5}" prs line n branch title key found rows cap="${CHIEF_MUST_CAP:-30}" total=0 npr=0 nop=0
    local mirror f fm fv st created ver rest_ pstem pdate prio ttl fresh resume_rc
    printf '## Must disposition\n\n'
    printf 'Rule on each row (relaunch, GO, park or close) before dispatching.\n\n'
    mirror="$(must_mirror)"
    # shellcheck disable=SC2016  # the backticks are literal markdown code spans
    {
        must_open_notes_rows "$pdir" "$mirror" "$cap"
        prs="$(bash "$HERE/../chief-kit/handoff-facts.sh" prs "$pdoc" --repo "$repo" 2>/dev/null)" || prs=""  # swallow-ok: an unreadable PR list names no row; the orphan-PR gate already ran
        while IFS= read -r line; do
            [[ "$line" =~ ^#([0-9]+)[[:space:]] ]] || continue
            n="${BASH_REMATCH[1]}"
            branch="$(printf '%s\n' "$line" | sed -n 's/.*(\([^()]*\))$/\1/p')"
            case "$branch" in dependabot/*) continue ;; esac
            title="${line#\#"$n" }"; title="${title% \("$branch"\)}"
            key=""
            if [[ "$line" =~ \[([A-Za-z][A-Za-z0-9]*-[0-9]+)\] ]]; then key="${BASH_REMATCH[1]}"
            elif [[ "$branch" =~ ([A-Za-z][A-Za-z0-9]*-[0-9]+) ]]; then key="${BASH_REMATCH[1]}"; fi
            found=""
            if [ -n "$key" ]; then
                found="$(printf '%s' "$live" | awk -F'\t' -v k="$(printf '%s' "$key" | tr '[:lower:]' '[:upper:]')" '{ d = toupper($2); sub(/.*\//, "", d); if (index(d, k "-") == 1 || index(d, "-" k "-") > 0) { print 1; exit } }')"
            fi
            [ -z "$found" ] || continue
            npr=$((npr + 1))
            [ "$npr" -le "$cap" ] || continue
            printf -- '- PR #%s (%s) has no live worker: %s\n' "$n" "$branch" "$title"
        done <<EOF_PRS
$prs
EOF_PRS
        [ "$npr" -le "$cap" ] || printf -- '- +%s more open PRs with no live worker: list them with gh pr list\n' "$((npr - cap))"
        resume_rc=0
        if [ -n "${CHIEF_MUST_RESUME_ROWS:-}" ]; then
            rows="$(bash "$CHIEF_MUST_RESUME_ROWS" 2>/dev/null)" || resume_rc=$?  # swallow-ok: the failure becomes a Must disposition row below
        else
            rows="$(timeout -k 2 90 bash "$kit/next-dispatchable.sh" --resume-only ${rmanifest:+--workers-from "$rmanifest"} 2>/dev/null)" || resume_rc=$?  # swallow-ok: the failure becomes a Must disposition row below
        fi
        if [ "$resume_rc" -ne 0 ]; then
            printf -- '- RESUME rows unavailable: next-dispatchable.sh --resume-only exited %s (124 is a timeout), so the In Progress tickets with no worker are not listed; re-run: bash %s --resume-only --workers-from %s\n' "$resume_rc" "$kit/next-dispatchable.sh" "$smanifest"
        fi
        while IFS=$'\t' read -r st ver rest_; do
            [ "$st" = RESUME ] || continue
            total=$((total + 1))
            [ "$total" -le "$cap" ] || continue
            printf -- '- RESUME row %s %s\n' "$ver" "$rest_"
        done <<EOF_ROWS
$rows
EOF_ROWS
        [ "$total" -le "$cap" ] || printf -- '- +%s more RESUME rows: list them with next-dispatchable.sh --resume-only\n' "$((total - cap))"
    }
    OPERATOR_DIRECTED_KEYS=""
    pstem="${pdoc##*/}"; pdate="$(printf '%s' "$pstem" | sed -n 's/.*-nextleg-\([0-9]\{4\}-[0-9]\{2\}-[0-9]\{2\}\).*/\1/p')"
    fv="$(awk '$0 == "## Live state" { s = 1; next } s && /^## / { exit } s && index($0, "focus-version:") == 1 { sub(/^[^:]*:[[:space:]]*/, ""); print; exit }' "$pdoc" | sed -n 's/^\(v[0-9][0-9.]*\).*/\1/p')"
    fresh=""
    if [ -n "$mirror" ] && [ -d "$mirror" ]; then
        fresh="$(find "$mirror" -maxdepth 1 -name .cursor.json -mmin "-${CHIEF_MUST_MIRROR_MIN:-1440}" -print -quit 2>/dev/null)" || fresh=""  # swallow-ok: an unreadable mirror reads as unavailable, said below
    fi
    if [ -z "$fresh" ]; then
        printf -- '- operator-directed tickets unavailable: the Jira mirror (%s) has no sync stamp (.cursor.json) newer than %s minutes, so no To Do ticket is listed; refresh the mirror, then list the operator-directed To Do tickets of the focus version by hand\n' "${mirror:-no path}" "${CHIEF_MUST_MIRROR_MIN:-1440}"
    else
        while IFS= read -r f; do
            key="${f##*/}"; key="${key%.md}"
            fm="$(sed -n '2,/^---$/p' "$f")"
            grep -q '^statusCategory: "To Do"$' <<< "$fm" || continue
            grep -q '^labels: .*"operator-directed"' <<< "$fm" || continue
            [ -z "$fv" ] || grep -q "^fixVersions: .*\"$fv\"" <<< "$fm" || continue
            printf '%s' "$live" | awk -F'\t' -v k="$key" '{ d = $2; sub(/.*\//, "", d); if (index(d, k "-") == 1 || index(d, "-" k "-") > 0) f = 1 } END { exit !f }' && continue
            created="$(sed -n 's/^created: "\([0-9-]*\)T.*$/\1/p' <<< "$fm")"
            prio="$(sed -n 's/^priority: "\(.*\)"$/\1/p' <<< "$fm")"
            ttl="$(sed -n 's/^# [A-Z][A-Z0-9]*-[0-9]*: //p' "$f" | head -n 1)"
            nop=$((nop + 1))
            if [ "$nop" -le "$cap" ]; then printf -- '- operator-directed %s (%s, no worker): %s\n' "$key" "${prio:-no priority}" "$ttl"; fi
            if { [ -n "$pdate" ] && [ -n "$created" ] && [[ ! "$created" < "$pdate" ]]; }; then
                OPERATOR_DIRECTED_KEYS="$OPERATOR_DIRECTED_KEYS$key "
            fi
        done < <(grep -l '"operator-directed"' "$mirror"/*.md 2>/dev/null | sort)
        [ "$nop" -le "$cap" ] || printf -- '- +%s more operator-directed To Do tickets with no worker: list them from the Jira mirror\n' "$((nop - cap))"
    fi
    for f in "$root"/.locks/queue/*.lock; do
        [ ! -f "$f/owner.json" ] || ! jq -e '.handover | strings | length > 0' "$f/owner.json" >/dev/null 2>&1 || continue
        [ -d "$f" ] || continue
        printf -- '- queue lock %s has no readable owner file, so the worker it holds is not listed; check it: bash %s status --sweep\n' "$(basename "$f" .lock)" "$repo/scripts/handover/queue-lock.sh"
    done
    if [ -n "$dead" ]; then
        printf -- '- retired from the fleet manifests (no live worker, nothing to relaunch from the row): %s\n' "$(printf '%s\n' "$dead" | awk -F'\t' 'NF { printf "%s%s", sep, $1; sep = ", " }')"
    fi
}

must_cap_cut() {
    MCAP="$1" MCUT="$2" MADD="$3" awk '
        function kind_of(l) {
            if (l ~ /not checked \(/) return ""
            if (l ~ /^- RESUME doc `/) return "open RESUME doc"
            if (l ~ /^- PR [#]/) return "open PR"
            if (l ~ /^- RESUME row /) return "RESUME row"
            if (l ~ /^- operator-directed /) return "operator-directed ticket"
            return ""
        }
        { line[++n] = $0; k = kind_of($0); kind[n] = k; if (k != "") total[k]++ }
        END {
            cap = ENVIRON["MCAP"] + 0; cut = ENVIRON["MCUT"] + 0; added = 0
            for (i = 1; i <= n; i++) {
                l = line[i]; k = kind[i]
                if (k != "") {
                    seen[k]++
                    if (seen[k] > cap) {
                        if (seen[k] == cap + 1) print "- +" (total[k] - cap) " more " k " rows (.must.txt)"
                        continue
                    }
                }
                if (cut && l ~ /^- / && length(l) > 140 && l !~ /unavailable|incomplete|bash |re-run:|check it:|check before relaunch|^- \+[0-9]+ more /) l = substr(l, 1, 140) " …"
                print l
                if (!added && i > 1 && line[i] == "" && line[i - 1] ~ /^Rule on each row/) { added = 1; if (ENVIRON["MADD"] != "") print ENVIRON["MADD"] }
            }
        }'
}

carry_operator_priority() {
    local k new="" has
    for k in $2; do
        grep -qwF "$k" <<< "$(awk '$0 == "## Live state" { f = 1; next } f && /^## / { exit } f && /^priority:/' "$1")" || new="$new$k "
    done
    new="${new% }"
    [ -n "$new" ] || return 0
    has="$(awk '$0 == "## Live state" { f = 1; next } f && /^## / { exit } f && /^priority:/ { print 1; exit }' "$1")"
    if SL_new="$new" SL_has="$has" awk '
        $0 == "## Live state" { f = 1; print; next }
        f && /^## / { f = 0 }
        f && !done && /^priority:/ {
            v = $0; sub(/^priority:[[:space:]]*/, "", v)
            if (v == "" || v == "none" || v ~ /^</) print "priority: " ENVIRON["SL_new"]; else print "priority: " ENVIRON["SL_new"] " | " v
            done = 1; next
        }
        f && !done && ENVIRON["SL_has"] == "" && /^board:/ { print "priority: " ENVIRON["SL_new"]; done = 1 }
        { print }' "$1" > "$1.prio" && mv "$1.prio" "$1"; then :; else
        rm -f "$1.prio"; err "warning: could not carry the operator-directed keys into the priority: line of $1"
    fi
}

superseded_direction_paras() {
    awk -v mode="$1" '
        function flush(   i, sup) {
            if (n == 0) return
            sup = (para[1] ~ /^RECOVERY ADMINISTRATION ONLY/ || para[1] ~ /^OPERATOR 2026-11-22 03:20Z/)
            if ((mode == "drop") == sup) for (i = 1; i <= n; i++) print para[i]
            n = 0; blank = 0
        }
        /^[[:space:]]*$/ { if (n) { para[++n] = $0; blank = 1 }; next }
        { if (blank) flush(); para[++n] = $0 }
        END { flush() }'
}

capq_awk() {
    cat <<'CAPQ_AWK_END'
function trim(s) { sub(/^[ \t]+/, "", s); sub(/[ \t]+$/, "", s); return s }
function balanced(s,   d, i, c) {
    d = 0
    for (i = 1; i <= length(s); i++) {
        c = substr(s, i, 1)
        if (c == "(") d++
        else if (c == ")") { if (d == 0) return 0; d-- }
    }
    return d == 0
}
function drop_clause(v, marker,   p, rest, q) {
    p = index(v, marker)
    if (!p) return v
    rest = substr(v, p + length(marker))
    q = index(rest, " || ")
    return substr(v, 1, p - 1) (q ? substr(rest, q) : "")
}
function is_hold_tok(tok,   w, n, a, i) {
    w = tok; gsub(/[^A-Za-z0-9_]/, " ", w)
    n = split(w, a, " ")
    for (i = 1; i <= n; i++) if (tolower(a[i]) == "held" || tolower(a[i]) == "hold") return 1
    return 0
}
function hold_end(s,   pos, rest, tok) {
    pos = 0; rest = s
    while (match(rest, /[^ \t]+/)) {
        tok = substr(rest, RSTART, RLENGTH)
        pos = pos + RSTART + RLENGTH - 1
        rest = substr(rest, RSTART + RLENGTH)
        if (tok ~ /^(wake|resume)=/) continue
        if (is_hold_tok(tok)) return pos
    }
    return 0
}
function is_held(s,   n, a, i) {
    n = split(s, a, /[ \t]+/)
    for (i = 1; i <= n; i++) if (a[i] !~ /^(wake|resume)=/ && is_hold_tok(a[i])) return 1
    return 0
}
BEGIN {
    seglim = ENVIRON["QSEG"] + 0; othlim = ENVIRON["QOTH"] + 0
    owed = "operator[ -](sign-?off|runs?|words|signs?|decides?|on telegram|only)|telegram ask|operator-owed"
    prev_a = 0; prev_m = 0; prev_k = 0
}
{
    v = $0
    if (match(v, / \|\| chief\.sh next queue overflow: older [0-9]+, shortened [0-9]+, moved [0-9]+/)) {
        split(substr(v, RSTART, RLENGTH), nn, /[^0-9]+/)
        prev_a = nn[2] + 0; prev_m = nn[3] + 0; prev_k = nn[4] + 0
        had = 1
        old = substr(v, RSTART)
        rest = old
        while (match(rest, /earlier: chief\.sh overflow --doc [^ ;]+/)) {
            earl[++ne] = substr(rest, RSTART + 33, RLENGTH - 33)
            rest = substr(rest, RSTART + RLENGTH)
        }
        if (match(old, /list: chief\.sh overflow --doc [^ ;]+/)) {
            oldlist = substr(old, RSTART + 30, RLENGTH - 30)
            d_old = oldlist; sub(/\/[^\/]*$/, "", d_old)
            d_new = ENVIRON["QDOC"]; sub(/\/[^\/]*$/, "", d_new)
            if (d_old != d_new) earl[++ne] = oldlist
        }
    }
    v = drop_clause(v, " || chief.sh next queue overflow:")
    if (index(v, " || older segments of this line:")) { had = 1; prev_a = prev_a + ENVIRON["QOLDER"] }
    v = drop_clause(v, " || older segments of this line:")
    t = index(v, "||")
    head = t ? substr(v, 1, t - 1) : v
    sub(/[ \t]+$/, "", head)
    tail = t ? " " substr(v, t) : ""
    n = split(head, seg, "|")
    oth = 0; shorten_n = 0; moved_n = 0; out = ""; hist = ""
    for (i = 1; i <= n; i++) {
        s = seg[i]; tt = trim(s)
        keep = s
        if (tt == "" || tolower(tt) ~ owed || !balanced(tt)) {
        } else if (is_held(tt)) {
            if (length(tt) > seglim && tt !~ / …$/) {
                he = hold_end(tt)
                pre = he ? substr(tt, 1, he) : ""
                if (he && balanced(pre)) {
                    short = pre
                    m = split(tt, tk, /[ \t]+/)
                    for (j = 1; j <= m; j++) if (tk[j] ~ /^(wake|resume)=/ && index(pre, tk[j]) == 0) short = short " " tk[j]
                    short = short " …"
                    if (length(short) < length(tt)) {
                        lead = s; sub(/[^ \t].*$/, "", lead)
                        keep = lead short
                        hist = hist "shortened: " tt "\n"; shorten_n++
                    }
                }
            }
        } else {
            oth += length(tt)
            if (i > 1 && oth > othlim) { hist = hist "moved: " tt "\n"; moved_n++; continue }
        }
        out = out (i == 1 ? "" : "|") keep
    }
    line = out tail
    earlier_clauses = ""
    for (i = 1; i <= ne; i++) earlier_clauses = earlier_clauses "; earlier: chief.sh overflow --doc " earl[i]
    if (had || shorten_n + moved_n > 0) line = line " || chief.sh next queue overflow: older " (prev_a) ", shortened " (prev_m + shorten_n) ", moved " (prev_k + moved_n) "; list: chief.sh overflow --doc " ENVIRON["QDOC"] earlier_clauses
    printf "%s\n", line
    printf "%s", hist > ENVIRON["QHIST"]
    printf "%d %d\n", shorten_n, moved_n > ENVIRON["QCNT"]
}
CAPQ_AWK_END
}
cap_queue_line() {
    local doc="$1" stem="$2" line new tmp
    line="$(awk '$0 == "## Live state" { f = 1; next } f && /^## / { exit } f && index($0, "queue:") == 1 { print; exit }' "$doc")"
    case "$line" in "queue: "*) ;; *) return 0 ;; esac
    tmp="$doc.cq"
    capq_awk > "$tmp.awk"
    new="$(printf '%s\n' "${line#queue: }" | LC_ALL=C QSEG="${CHIEF_QUEUE_SEGMENT_BYTES:-160}" QOTH="${CHIEF_QUEUE_OTHER_BYTES:-400}" QOLDER="${SEED_QUEUE_OLDER_N:-0}" QDOC="$doc" QHIST="$tmp.hist" QCNT="$tmp.cnt" awk -f "$tmp.awk")" \
        || { rm -f "$tmp.hist" "$tmp.cnt" "$tmp.awk"; err "warning: could not bound the queue: line of $doc; left as seeded"; return 0; }
    rm -f "$tmp.awk"
    if [ -s "$tmp.hist" ]; then
        if ! hist_file_append "$(dirname "$doc")" "queue: segments shortened or moved by chief.sh next from $stem" "$(cat "$tmp.hist")"; then
            rm -f "$tmp.hist" "$tmp.cnt"; err "warning: could not write the queue history; left the queue: line as seeded"; return 0
        fi
    fi
    rm -f "$tmp.hist" "$tmp.cnt"
    [ "$new" != "${line#queue: }" ] || return 0
    if CQ_NEW="queue: $new" awk '
        $0 == "## Live state" { f = 1; print; next }
        f && /^## / { f = 0 }
        f && !d && index($0, "queue:") == 1 { print ENVIRON["CQ_NEW"]; d = 1; next }
        { print }' "$doc" > "$tmp"; then
        atomic_write "$doc" < "$tmp" || err "warning: could not write the bounded queue: line into $doc"
        rm -f "$tmp"
    else
        rm -f "$tmp"; err "warning: could not write the bounded queue: line into $doc"
    fi
}

POOL_KEPT=""
POOL_DROPPED=""
split_pool_lines() {
    local lines="$1" probe="$2.pools" keys done_keys="" merged="" json="" tb split us
    us="$(printf '\037')"
    POOL_KEPT="$lines"; POOL_DROPPED=""
    [ -n "$lines" ] || return 0
    keys="$(printf '%s\n' "$lines" | awk '{
        s = $0; sub(/^pool-disposition:[ \t]*/, "done:", s)
        while (match(s, /done:[A-Z][A-Z0-9_]*-[0-9]+/)) {
            k = substr(s, RSTART + 5, RLENGTH - 5); if (!seen[k]++) print k
            s = substr(s, RSTART + RLENGTH)
        } }')"
    if [ -n "$keys" ]; then
        if { echo '## Live state'; printf '%s\n' "$keys" | sed 's/.*/pool-disposition: & hold probe/'; } > "$probe" &&
            done_keys="$(bash "$HERE/../chief-kit/orphan-pr-check.sh" --stale-report --doc "$probe")"; then
            done_keys="$(printf '%s\n' "$done_keys" | awk -F'\t' '$1 == "DONE-POOL" { print $2 }' | tr '\n' ' ')"
        else
            done_keys=""; err "warning: the Done keys could not be read; no pool-disposition: line is dropped as Done"
        fi
        rm -f "$probe"
    fi
    if grep -qE '[[:space:]]wake=[^[:space:]]*pr[:-][0-9]' <<< "$lines"; then
        if [ -n "${ORPHAN_PR_CHECK_PRS_ALL:-}" ]; then
            json="$(cat "$ORPHAN_PR_CHECK_PRS_ALL")" || json=""  # read-sink-ok: a test seam for the gh output, parsed as JSON and never used as a prompt
        elif [ -z "${ORPHAN_PR_CHECK_PRS:-}" ]; then
            tb="$(bash -c '. "$1" >/dev/null 2>&1; printf %s "$_TIMEOUT_BIN"' _ "$HERE/../../lib/timeout-bin.sh")"
            json="$(cd "${project_dir:-$repo}" && GH_READ_NO_MAIN_FALLBACK=1 ${tb:+"$tb" -k 2 30} "$HERE/../../lib/gh-read.sh" pr list --state merged --limit 1000 --json number,state)" || json=""
        fi
        if [ -z "$json" ] || ! merged="$(jq -r '.[] | select(.state == "MERGED") | .number' <<< "$json")"; then
            merged=""; err "warning: the merged PRs could not be read; no pool-disposition: line is dropped on a wake=pr:"
        fi
        merged="$(printf '%s\n' "$merged" | tr '\n' ' ')"
    fi
    if ! split="$(printf '%s\n' "$lines" | PL_DONE="$done_keys" PL_MERGED="$merged" awk '
        BEGIN {
            n = split(ENVIRON["PL_DONE"], t, " "); for (i = 1; i <= n; i++) isdone[t[i]] = 1
            n = split(ENVIRON["PL_MERGED"], t, " "); for (i = 1; i <= n; i++) ismerged[t[i]] = 1
        }
        {
            v = $0; sub(/^pool-disposition:[ \t]*/, "", v)
            n = split(v, a, /[ \t]+/); why = ""
            if (n >= 3 && a[2] ~ /^(slice|close|question|hold|park)$/) {
                if (a[1] in isdone) why = a[1] " is Done"
                for (i = 3; i <= n && why == ""; i++) {
                    if (a[i] !~ /^wake=/) continue
                    m = split(substr(a[i], 6), e, ",")
                    for (j = 1; j <= m && why == ""; j++) {
                        pr = ""
                        if (e[j] ~ /^pr:[0-9]+$/) pr = substr(e[j], 4)
                        else if (e[j] ~ /^pr-[0-9]+-merge$/) { pr = e[j]; gsub(/[^0-9]/, "", pr) }
                        if ((pr != "" && (pr in ismerged)) || (e[j] ~ /^done:/ && (substr(e[j], 6) in isdone))) why = "wake=" e[j] " fired"
                    }
                }
            }
            if (why == "") print "K\037" $0; else print "D\037" a[1] "\037" why "\037" $0
        }')"; then
        err "warning: could not sort the pool-disposition: lines; carried them all"
        return 0
    fi
    POOL_KEPT="$(printf '%s\n' "$split" | sed -n "s/^K$us//p")"
    POOL_DROPPED="$(printf '%s\n' "$split" | sed -n "s/^D$us//p")"
}

# seed_live_fields <doc> <predecessor live state> <predecessor stem> [<predecessor doc>]: replace each
# `<field>: <...>` placeholder line in the doc's `## Live state` with the
# predecessor's value, verbatim; a field the predecessor lacks keeps its
# placeholder. Two exceptions: `workers:` seeds only the open workers
# (open_legs_block) and `last GO:` only the last GO (latest_go_only). What they
# leave out is appended byte for byte, under a header naming this run, to
# <doc dir>/specs/history/chief-live-state-<stem>.md (the file the tick tells a chief
# to move shift history to, so earlier content survives), named in LS_HISTORY_REF
# for the HANDOFF; a failed write seeds both whole.
LS_HISTORY_REF=""
SEED_QUEUE_OLDER_N=0
CHAIN_RENAMED=0
seed_live_fields() {
    local doc="$1" live="$2" stem="$3" workers go new_legs new_go hdir hfile sep="" wkey=workers
    # the predecessor's worker line is `workers:`; the pre-rename `legs:` is read only while legacy
    # names are on, and `workers:` wins when it has both. The successor's own line keeps the
    # name its template ships.
    if ! printf '%s\n' "$live" | awk '/^workers:/ { f = 1 } END { exit !f }' && legacy_names_on; then wkey=legs; fi
    workers="$(seeded_live_field "$live" "$wkey")"
    go="$(seeded_live_field "$live" "last GO")"
    new_legs="$(open_legs_block "$workers" "${5:-${doc%.md}.fleet.json}")"
    new_go="$(latest_go_only "$go")"
    [ "$CHAIN_RENAMED" -ne 1 ] || new_go="$(printf '%s\n' "$new_go" | sed -E 's/[;,] earlier [`#]?[0-9]+:[0-9a-f]{7,}.*$//')"
    if [ "$new_legs" != "$workers" ] || [ "$new_go" != "$go" ]; then
        hdir="$(dirname "$doc")/specs/history"
        hfile="$hdir/chief-live-state-$stem.md"
        [ ! -s "$hfile" ] || sep=$'\n'
        if mkdir -p "$hdir" && { printf '%s# Live state trimmed by chief.sh next from %s at %s\n\n%s: %s\nlast GO: %s\n' "$sep" "$stem" "$(date -u +%Y-%m-%dT%H:%MZ)" "$wkey" "$workers" "$go" >> "$hfile"; } 2>/dev/null; then
            LS_HISTORY_REF="$hfile"
        else
            err "warning: could not write the Live state history to $hfile; seeded the workers: and last GO: lines whole"
            new_legs="$workers"; new_go="$go"
        fi
    fi
    LIVE_WORKER_ROWS=""
    if [ -n "${4:-}" ]; then
        LIVE_WORKER_ROWS="$(live_worker_rows "$4" "$(dirname "$4")")"
        new_legs="$(carry_live_workers "$new_legs" "$LIVE_WORKER_ROWS" "$workers" "${6:-}")"
    fi
    local pools key why line
    pools="$(printf '%s\n' "$live" | sed -n '/^pool-disposition:/p')"
    split_pool_lines "$pools" "$doc"
    if [ -n "$POOL_DROPPED" ]; then
        hdir="$(dirname "$doc")/specs/history"
        hfile="$hdir/chief-live-state-$stem.md"
        sep=""; [ ! -s "$hfile" ] || sep=$'\n'
        if mkdir -p "$hdir" && { { printf '%s# Live state trimmed by chief.sh next from %s at %s\n\npool-disposition lines dropped:\n' "$sep" "$stem" "$(date -u +%Y-%m-%dT%H:%MZ)"
                printf '%s\n' "$POOL_DROPPED" | awk -F'\037' '{ print $3 }'; } >> "$hfile"; } 2>/dev/null; then
            LS_HISTORY_REF="$hfile"
            while IFS=$'\037' read -r key why line; do
                printf 'next: dropped pool-disposition line of %s (%s): %s\n' "$key" "$why" "$line" >&2
            done <<< "$POOL_DROPPED"
        else
            err "warning: could not write the Live state history to $hfile; carried every pool-disposition: line"
            POOL_KEPT="$pools"
        fi
    fi
    if [ -n "$pools" ]; then
        new_legs="$(printf '%s\n' "$new_legs" | sed '/^pool-disposition:/d')"
    fi
    # queue: only the newest segment (queue_newest_segment names the markers of an earlier chief's);
    # the older ones are kept byte for byte in the dated history file and the line points at it.
    local queue newest seg moved kept
    queue="$(seeded_live_field "$live" queue)"
    newest="$(queue_newest_segment "$queue")"
    if [ "$newest" != "$queue" ]; then
        moved=""; kept=""
        SEED_QUEUE_OLDER_N=0
        while IFS= read -r seg; do
            [ -n "$seg" ] || continue
            if queue_segment_owed "$seg"; then kept="$kept$seg"; else moved="$moved$seg"; SEED_QUEUE_OLDER_N=$((SEED_QUEUE_OLDER_N + 1)); fi
        done < <(queue_older_segments "${queue#"$newest"}")
        if [ -z "$moved" ]; then
            queue="$newest$kept"
        elif hist_file_append "$(dirname "$doc")" "queue: older segments, trimmed by chief.sh next from $stem" "$moved"; then
            queue="$newest$kept || older segments of this line: $HIST_REL"
        else
            err "warning: could not write the older queue segments to the history file; seeded the queue: line whole"
        fi
    fi
    local gone
    if [ -n "${4:-}" ] && gone="$(bash "$HERE/../chief-kit/orphan-pr-check.sh" --gone-held --doc "$4" --repo "${project_dir:-$repo}" 2>/dev/null)" && [ -n "$gone" ]; then  # swallow-ok: an unreadable PR list or doc drops nothing, the queue: line seeds as read
        queue="$(SL_gone="$gone" awk '
            BEGIN { n = split(ENVIRON["SL_gone"], g, "\n"); for (i = 1; i <= n; i++) drop[g[i]] = 1 }
            {
                t = index($0, "||"); head = t ? substr($0, 1, t - 1) : $0; tail = t ? substr($0, t) : ""
                m = split(head, seg, "|"); out = ""; sep = ""
                for (i = 1; i <= m; i++) if (!(seg[i] in drop)) { out = out sep seg[i]; sep = "|" }
                sub(/^[ \t]+/, "", out); sub(/[ \t]+$/, "", out)
                if (tail != "") out = (out == "" ? "" : out " ") tail
                print (out == "" ? "none" : out)
            }' <<< "$queue")"
    fi
    SL_workers="$new_legs" SL_queue="$queue" SL_pools="$POOL_KEPT" \
    SL_last_GO="$new_go" SL_acked="$(seeded_live_field "$live" acked)" awk '
        $0 == "## Live state" { f = 1; print; next }
        f && /^## / { f = 0 }
        f && /^(workers|legs|queue|last GO|acked): </ {
            name = substr($0, 1, index($0, ":") - 1); v = ENVIRON["SL_" (name == "last GO" ? "last_GO" : (name == "legs" ? "workers" : name))]
            if (v != "") print name ": " v; else print
            if ((name == "workers" || name == "legs") && ENVIRON["SL_pools"] != "") print ENVIRON["SL_pools"]
            next
        }
        { print }' "$doc" > "$doc.seed" || { rm -f "$doc.seed"; err "could not seed the Live state into $doc"; exit 1; }
    mv "$doc.seed" "$doc"
}

# ACTION ZERO steps 2-6 run here, so the successor verifies their results
# instead of spending turns on them. Read-only: the successor acquires its own
# lock (step 8, --lock-only). The DOC section is dropped, the doc carries its
# own Live state, and so is C29: it must see the successor's own session,
# which does not exist yet. A failing run, or one cut at ACTION_ZERO_SECS
# (default 300), leaves an unavailable line, never stops next.
precompute_action_zero() {
    local doc="$1" az="${ACTION_ZERO_SCRIPT:-$kit/action-zero.sh}" out arc=0 tb jall jline jn jitems full_note="" sumf
    sumf="${doc%.md}.action-zero.txt"
    tb="$(bash -c '. "$1" >/dev/null 2>&1; printf %s "$_TIMEOUT_BIN"' _ "$HERE/../../lib/timeout-bin.sh" 2>/dev/null)" # swallow-ok: no timeout binary = an unbounded run
    jall="$(judges_owed_now)"
    jline="$jall"
    if [ "${CHIEF_AZ_SUMMARY:-1}" = 0 ]; then
        out="$(${tb:+"$tb" -k 2 "${ACTION_ZERO_SECS:-300}"} bash "$az" --doc "$doc" --root "$root" --prefix "$prefix" --repo "$repo" 2>&1)" || arc=$?
        out="$(printf '%s\n' "$out" | awk '/^== (DOC|C29)$/ { s = 1; next } /^== / { s = 0 } !s')"
    else
        out="$(${tb:+"$tb" -k 2 "${ACTION_ZERO_SECS:-300}"} bash "$az" --doc "$doc" --root "$root" --prefix "$prefix" --repo "$repo" --summary "$sumf" 2>&1)" || arc=$?
        if [ -f "$sumf" ]; then
            if awk '/^== (DOC|C29)$/ { s = 1; next } /^== / { s = 0 } !s' "$sumf" > "$sumf.tmp"; then
                mv "$sumf.tmp" "$sumf" || rm -f "$sumf.tmp"
            else
                rm -f "$sumf.tmp"
            fi
        else
            printf '%s\n' "$out" > "$sumf"
        fi
        out="$(printf '%s\n' "$out" | grep -v -e '^c29:' -e '^doc:' -e '^full output: ' || :)"  # swallow-ok: an empty result is the unavailable line below
        { printf '\n== JUDGES OWED\n'; printf '%s\n' "$jall"; } >> "$sumf" 2>/dev/null || err "warning: could not append the judges owed to $sumf"
        case "$jall" in
            "JUDGE-OWED: "*) ;;
            *) jn="$(printf '%s\n' "$jall" | grep -c '^JUDGE-OWED ' || :)"  # swallow-ok: grep -c exits 1 on a count of 0
               jitems="$(printf '%s\n' "$jall" | awk -F' — ' '/^JUDGE-OWED / { q = $1; sub(/^JUDGE-OWED /, "", q); sub(/ .*/, "", q); k = $2; sub(/.* on /, "", k); if (q == "unknown") k = ""; printf "%s%s%s", (n++ ? ", " : ""), q, (k == "" ? "" : " " k) }')"
               jline="judges owed: $jn | $jitems" ;;
        esac
        full_note=" Everything the call printed, and each judge's brief path, beside this doc: \`${sumf##*/}\`."
    fi
    [ "$arc" -eq 0 ] || out="$out
unavailable (action-zero.sh exited $arc): run it yourself"
    AZ_BLOCK="### Pre-computed by chief.sh next at $(date -u +%Y-%m-%dT%H:%MZ)

Steps 2–6 ran when \`next\` wrote this doc: verify these results, do not re-run them.${full_note}
Re-run action-zero.sh only if they are over 15 minutes old or a line reads unavailable.
C29 is left out (it must see your own session): after the parallel reads, run it as its own call alone in its turn
(auto mode drops a batched call's verdict), never inside the step 1 or step 8 batch, then step 1's call:
\`bash \"$repo/scripts/himmel-doctor.sh\" --only C29\`

\`\`\`text
$out
\`\`\`

Judges owed (chief-sections/judge.md):
$jline" awk '{ print } !d && /^## ACTION ZERO/ { print ""; print ENVIRON["AZ_BLOCK"]; d = 1 }
        END { if (!d) { print ""; print ENVIRON["AZ_BLOCK"] } }' "$doc" > "$doc.az" \
        || { rm -f "$doc.az"; err "could not write the pre-computed ACTION ZERO into $doc"; return 0; }
    mv "$doc.az" "$doc"
}

doc_sizes() {
    LC_ALL=C awk '
        { b = length($0) + 1; whole += b }
        $0 == "## Current direction" { dir = 1; dirb += b; next }
        dir && /^## / { dir = 0 }
        dir { dirb += b }
        END { print whole, whole - dirb }' "$1"
}

doc_budget_check() {
    [ "$1" -le "${CHIEF_DOC_BUDGET_BYTES:-30720}" ] && [ "$2" -le "${CHIEF_DOC_OUTSIDE_BYTES:-26000}" ]
}

doc_budget_report() {
    local doc="$1" sizes whole outside parts row i=0 budget="${CHIEF_DOC_BUDGET_BYTES:-30720}" limit="${CHIEF_DOC_OUTSIDE_BYTES:-26000}"
    sizes="$(doc_sizes "$doc")"; whole="${sizes% *}"; outside="${sizes#* }"
    doc_budget_check "$whole" "$outside" && return 0
    parts="$(LC_ALL=C awk '
        function flush() { if (name != "") printf "%d\t%s\n", n, name }
        /^## / { flush(); name = substr($0, 4); sub(/ —.*/, "", name); n = 0 }
        { n += length($0) + 1 }
        END { flush() }' "$doc" | sort -rn | sed -n '1,3p' | awk -F'\t' '{ printf "%s%s %s", (NR > 1 ? ", " : ""), $2, $1 }')"
    local pool_note
    pool_note="$(LC_ALL=C awk '/^## / { live = ($0 == "## Live state") } live && index($0, "pool-disposition:") == 1 { n++; b += length($0) + 1 } END { if (n) printf "; carried pool-disposition lines: %d, %d bytes", n, b }' "$doc")"
    while [ "$i" -lt 3 ]; do
        i=$((i + 1))
        row="- doc over budget: $whole/$budget bytes, $outside/$limit outside Current direction; largest: $parts$pool_note. Shrink it before the next hand-over."
        if ! DB_ROW="$row" awk '
                function put() { if (!done) { print ENVIRON["DB_ROW"]; done = 1 } }
                /^## / && !/^## Must disposition/ { inm = 0 }
                inm && /^- doc over budget: / { next }
                /^## Must disposition/ { inm = 1; print; next }
                inm && /^Rule on each row/ { print; lead = 1; next }
                inm && lead && /^$/ { print; put(); lead = 0; next }
                /^## Current direction/ && !done && !inm { print "## Must disposition"; print ""; print "Rule on each row (relaunch, GO, park or close) before dispatching."; print ""; print ENVIRON["DB_ROW"]; print ""; done = 1 }
                { print }' "$doc" > "$doc.db"; then
            rm -f "$doc.db"; err "warning: could not write the over-budget row into $doc"; break
        fi
        mv "$doc.db" "$doc" || { err "warning: could not write the over-budget row into $doc"; break; }
        sizes="$(doc_sizes "$doc")"
        [ "$whole $outside" != "$sizes" ] || break
        whole="${sizes% *}"; outside="${sizes#* }"
    done
    echo "chief.sh: doc-over-budget $whole/$budget outside-direction $outside/$limit: $parts" >&2
}

# The HANDOFF's "Start, plan and design in flight" section: one pointer line per
# item, built from the listing alone, so no item is ever opened and the cost stays flat.
# Nothing listed (or nothing readable) writes nothing, not even the heading.
inflight_rows() { # <directory holding specs/> <days>: mtime TAB path; always runs in a pipeline, so the cd stays local
    cd "$1/specs" 2>/dev/null || return 0  # swallow-ok: an unreadable source lists nothing
    # find exits 1 on an absent directory; whatever it did list still counts
    find designs design plans plan proposals proposal -maxdepth 1 -type f -name '*.md' ! -name '*.md.*' -mtime "-$2" 2>/dev/null |  # gnu-ok: BSD find has -maxdepth too
        while IFS= read -r path; do printf '%s\t%s\n' "$(date -r "$path" '+%Y-%m-%d %H:%M')" "$path"; done
}
inflight_section() { # <directory holding specs/>
    local cap="${CHIEF_INFLIGHT_CAP:-10}" days="${CHIEF_INFLIGHT_DAYS:-2}" rows total stamp path kind key
    rows="$(inflight_rows "$1" "$days" | sort -r)"
    [ -n "$rows" ] || return 0
    total="$(printf '%s\n' "$rows" | wc -l | tr -d ' ')"
    printf '## Start, plan and design in flight\n\n'
    # shellcheck disable=SC2016  # the backticks are literal markdown code spans
    printf 'Files under `specs/` beside this note, changed in the last %s days, newest first.\n\n' "$days"
    printf '%s\n' "$rows" | sed -n "1,${cap}p" | while IFS="$(printf '\t')" read -r stamp path; do
        case "$path" in
            design*) kind=design ;;
            plan*) kind=plan ;;
            *) kind=start ;;
        esac
        key="no ticket key"
        if [[ "${path##*/}" =~ [A-Z][A-Z0-9]+-[0-9]+ ]]; then key="${BASH_REMATCH[0]}"; fi
        printf -- '- specs/%s — %s, %s, changed %s\n' "$path" "$kind" "$key" "$stamp"
    done
    [ "$total" -le "$cap" ] || printf '+%s more\n' "$((total - cap))"
}

cmd_next() {
    [ -f "$console_template" ] || { err "missing template $console_template"; exit 2; }
    [ -f "$handoff_template" ] || { err "missing template $handoff_template"; exit 2; }

    local predecessor_doc predecessor_base predecessor_stem predecessor_letter predecessor_live_state predecessor_board predecessor_tracker
    predecessor_doc="$(resolve_predecessor)" || { err "no predecessor console doc found under $state_dir for '$name' — pass --doc <path>"; exit 1; }
    # An explicit --doc / CHIEF_DOC is used as given, with no existence
    # check inside resolve_predecessor (the auto-discovery branches already
    # only ever return a path that exists) — a typo with a plausible
    # basename must not be allowed to happily create a successor and a
    # HANDOFF for a chief that was never there.
    if [ ! -f "$predecessor_doc" ]; then
        err "predecessor console doc does not exist: $predecessor_doc"
        exit 1
    fi
    # The predecessor's `## Live state` (nonces, lock
    # tokens, held queue, last GO) is seeded into the successor's own Live state
    # below (open workers and the last GO only; the rest goes to the history
    # file, see seed_live_fields), its one on-disk copy: the HANDOFF only points at it, so
    # the successor never re-copies authority-bearing state by hand and
    # `action-zero.sh --render-workers` finds every nonce it keeps. Absent section
    # -> empty string -> each field falls back to its template placeholder.
    predecessor_live_state="$(awk '
        $0 == "## Live state" { f = 1; print; next }
        f && /^## / { exit }
        f { print }
    ' "$predecessor_doc")"
    check_live_line_kept decisions DECISIONS-DROP "$predecessor_doc" "$predecessor_live_state" || exit 1
    check_live_line_kept priority PRIORITY-DROP "$predecessor_doc" "$predecessor_live_state" || exit 1
    check_rulings_recorded "$predecessor_doc" "$predecessor_live_state" || exit 6
    check_direction_real "$predecessor_doc" || exit 7
    check_direction_companions "$predecessor_doc" || exit 7
    check_workers_listed "$predecessor_doc" "$predecessor_live_state" || exit 1
    check_no_orphan_pr "$predecessor_doc" || exit 8
    check_owed_ledger "$(dirname "$predecessor_doc")" || exit 9
    check_silent_workers_acted "$predecessor_doc" || exit 12
    check_resume_docs_woken "$predecessor_doc" || exit 13
    check_handoff_items_owed "${predecessor_doc%.md}-HANDOFF.md" "$(dirname "$predecessor_doc")" || exit 11
    # The outgoing direction rides into the successor doc and the HANDOFF; the
    # successor's block starts as the predecessor's (a stale one is not detected).
    local predecessor_direction
    predecessor_direction="$(direction_block "$predecessor_doc" | sed '/./,$!d')"
    # The chief board's local path rides on the `board:` line
    # of that Live state; the successor's own Live state starts from it, so it
    # re-renders the same file.
    predecessor_board="$(printf '%s\n' "$predecessor_live_state" | sed -n 's/^board:[[:space:]]*//p' | head -n 1)"
    case "$predecessor_board" in
        ""|"none yet"*) predecessor_board="none yet — render it locally at ACTION ZERO step 12" ;;
    esac
    # The roadmap tracker's path rides on `tracker:` the same way.
    predecessor_tracker="$(printf '%s\n' "$predecessor_live_state" | sed -n 's/^tracker:[[:space:]]*//p' | head -n 1)"
    [ -n "$predecessor_tracker" ] || predecessor_tracker="none"
    predecessor_base="$(basename "$predecessor_doc")"
    predecessor_stem="${predecessor_base%.md}"
    CHIEF_BUS_PREDECESSOR="$predecessor_stem"
    if [[ "$predecessor_stem" =~ ^[A-Z0-9]+-nextleg-[0-9]{4}-[0-9]{2}-[0-9]{2}([A-Z]{1,2})-(.+)$ ]]; then
        predecessor_letter="${BASH_REMATCH[1]}"
        [ "$(chief_name "${BASH_REMATCH[2]}")" = "$name" ] || CHAIN_RENAMED=1
    else
        err "cannot parse predecessor doc name '$predecessor_base' (expected <prefix>-nextleg-<date><letter>-<name>.md)"
        exit 1
    fi
    # An explicit --date pre-mints a NEW day's chain (the whole point: a
    # 23:5x chief at letter Z mints tomorrow's chief immediately) and
    # starts that chain at "A". With no --date, the successor continues the
    # predecessor's own bijective sequence (Z -> AA -> ... -> ZZ) regardless
    # of whether the calendar day has actually rolled over since (case 15:
    # a predecessor dated yesterday still continues to today's next letter).
    local successor_letter
    if [ -n "$DATE_ARG" ]; then
        successor_letter="A"
    else
        successor_letter="$(next_letter "$predecessor_letter")" || { err "predecessor '$predecessor_base' is already at letter ZZ — no successor letter available (past ZZ)"; exit 1; }
    fi

    local doc="$state_dir/${prefix}-nextleg-${successor_date}${successor_letter}-${name}.md"
    local session="${prefix}-nextleg-${successor_date}${successor_letter}-${name}"
    # The Telegram inbox, resolved here (same default as
    # arm-resume.sh / bus.ts) so step 10/11 print a literal, runnable path.
    local inbox="${BRIDGE_ROOT:-$HOME/.claude/handover/bridge}/consoles/${session}.md"
    # HANDOFF sits beside the predecessor's OWN doc, not in $state_dir — a
    # --doc pointing outside $state_dir (a different bucket, a different
    # root entirely) must still get its HANDOFF written next to it.
    local predecessor_dir predecessor_handoff predecessor_handoff_ref successor_doc_ref
    predecessor_dir="$(dirname "$predecessor_doc")"
    # Canonicalise: a RELATIVE --doc outside $state_dir would otherwise
    # leave predecessor_handoff_ref relative too, breaking the "absolute
    # reference" promise below the moment the successor is launched from a
    # different cwd. _arm_realpath (sourced via handover-path.sh) is the
    # repo's own portable realpath — GNU `realpath -m`, else python
    # pathlib, else unchanged — so this needs no GNU-only flag of its own.
    # Canonicalising also makes the state_dir comparison below robust to a
    # relative --doc that happens to point INSIDE state_dir.
    predecessor_dir="$(_arm_realpath "$predecessor_dir")"
    predecessor_handoff="$predecessor_dir/${predecessor_stem}-HANDOFF.md"
    local predecessor_digest="$predecessor_dir/${predecessor_stem}-DIGEST.md" predecessor_digest_ref
    # The successor doc must be able to actually RESOLVE this reference: a
    # bare basename only works when the HANDOFF sits in the successor's own
    # state_dir (the common case); a cross-bucket --doc needs the absolute
    # path, since the successor would otherwise look for it next to itself
    # and never find it.
    if [ "$predecessor_dir" = "$state_dir" ]; then
        predecessor_handoff_ref="$(basename "$predecessor_handoff")"
        successor_doc_ref="$(basename "$doc")"
    else
        predecessor_handoff_ref="$predecessor_handoff"
        successor_doc_ref="$doc"
    fi
    predecessor_digest_ref="${predecessor_handoff_ref%-HANDOFF.md}-DIGEST.md"
    local fill_signal="$chain_dir/sig-$session"
    local log="$chain_dir/launch-$session.log"

    if [ "$DRY_RUN" -eq 1 ]; then
        echo "would-doc: $doc"
        echo "would-session: $session"
        if [ -f "$predecessor_handoff" ]; then
            echo "would-handoff: $predecessor_handoff (exists — left unchanged)"
        else
            echo "would-handoff: $predecessor_handoff"
        fi
        if [ -n "$project_dir" ]; then
            echo "would-project: $project_dir"
        fi
        launch_line=$(launch_cmd "$session" "$doc") || exit $?
        echo "would-launch: $launch_line"
        if [ "$ARM" -eq 1 ]; then
            echo "would-armed: name=$session doc=$doc signal=$fill_signal deadline=$deadline_epoch log=$log"
            echo "would-arm-log: $log"
        fi
        return 0
    fi

    # An opt-out disarms any marker an earlier attempt left, before the successor-doc check
    # below can exit: a retry that stops there must not leave the old successor armed.
    local pred_inbox="${BRIDGE_ROOT:-$HOME/.claude/handover/bridge}/consoles/${predecessor_stem}.md"
    [ "$RELAY_ON_LIVE" -eq 1 ] || rm -f "$pred_inbox.relay-on-live"
    wait_launches_settled "$predecessor_dir/${predecessor_stem}.fleet.json" || exit 10

    # The successor doc is never re-rendered once it exists: unlike the
    # HANDOFF just below (existence-guarded) and `new` (which bumps the
    # letter), a second `next --doc <same predecessor>` would otherwise
    # silently destroy whatever the successor already wrote. Claimed the
    # same atomic-exclusive-create way `new` claims a letter (closes the
    # same check-then-write race), but a collision here is an ERROR, not an
    # advance — `next` computes exactly one successor letter, never a range
    # to retry across.
    mkdir -p "$state_dir"
    seed_standing_rules
    local legacy_doc="$state_dir/${prefix}-nextleg-${successor_date}${successor_letter}-${old_name}.md"
    if [ -e "$legacy_doc" ]; then
        err "successor letter ${successor_letter} is already held by $legacy_doc, refusing to claim it twice"
        exit 1
    fi
    set -C
    if ! : 2>/dev/null > "$doc"; then
        set +C
        err "successor doc already exists, refusing to re-render it: $doc"
        exit 1
    fi
    set +C

    # This invocation owns the exclusively claimed stub. Any abort before
    # both renders finish (including render_template's exit) must remove it
    # so a repaired template or directory can be retried without hand cleanup.
    NEXT_STUB_DOC="$doc"

    # `next` never acquires a lock itself (the successor takes its own at
    # ACTION ZERO) — so, unlike `new`, there is no real token to carry here.
    # An honest, explicit placeholder rather than an empty string: the
    # successor's own ACTION ZERO acquires and records it, exactly as the
    # chief-template's own instructions already tell it to.
    local predecessor_manifest successor_manifest staged_manifest manifest_note carried_docs=""
    predecessor_manifest="$predecessor_dir/${predecessor_stem}.fleet.json"
    successor_manifest="${doc%.md}.fleet.json"
    staged_manifest="$successor_manifest.staged"
    manifest_note="none carried (the predecessor had no manifest); create it with fleet-manifest.sh add"
    if [ -f "$predecessor_manifest" ]; then
        local carried carried_at
        carried_at="$(date -u +%Y-%m-%dT%H:%M:%SZ)"
        NEXT_STUB_STAGED="$staged_manifest"
        cp "$predecessor_manifest" "$staged_manifest" || { err "could not copy fleet manifest $predecessor_manifest to $staged_manifest"; exit 1; }
        carried_docs="$(jq -r "$JQ_W"'W[]? | objects | .doc // empty' "$staged_manifest")" || { err "cannot read the rows of $predecessor_manifest"; exit 1; }
        local kept_from=""
        if [ -f "$successor_manifest" ]; then
            kept_from="$(jq -r '.carried_from // empty' "$successor_manifest")" || { err "cannot read the leftover $successor_manifest; move it aside and run next again"; exit 1; }
        fi
        if [ "$kept_from" = "$predecessor_manifest" ]; then
            if carried="$(jq --slurpfile e "$successor_manifest" '(.workers // .legs // []) as $w | .workers = $w + [($e[0].workers // $e[0].legs // [])[] | select(.doc as $x | any($w[]; .doc == $x) | not)] | del(.legs)' "$staged_manifest")"; then
                printf '%s\n' "$carried" > "$staged_manifest"
            else
                err "could not keep the rows of $successor_manifest"; exit 1
            fi
        fi
        if carried="$(jq --arg p "$predecessor_manifest" --arg t "$carried_at" '. + {carried_from: $p, carried_at: $t}' "$staged_manifest")"; then
            printf '%s\n' "$carried" > "$staged_manifest"
        else
            err "warning: could not record the predecessor's manifest in $successor_manifest; ACTION ZERO will not carry a launch that lands after this copy"
        fi
        repoint_resume_rows "$staged_manifest"
        manifest_note="carried from the predecessor, already in place: start the waiter with --workers-from on it"
    fi
    # One Read: the tracker line keeps its pinned head (decision 286) and the Current
    # direction an index of readings; the history tails go, byte for byte, to the dated history
    # file the tracker line names, and the full text of every ruling to the companion files
    # the direction names. A failed write seeds the line whole.
    local tracker_kept dir_short dir_rc
    tracker_kept="$(tracker_head "$predecessor_tracker")"
    if [ "$tracker_kept" != "$predecessor_tracker" ]; then
        if hist_file_append "$state_dir" "tracker: history tail, trimmed by chief.sh next from $predecessor_stem" "${predecessor_tracker#"$tracker_kept"}"; then
            predecessor_tracker="$tracker_kept — history: $HIST_REL"
        else
            err "warning: could not write the tracker history to the history file; seeded the tracker: line whole"
        fi
    fi
    if [ "$predecessor_dir" != "$state_dir" ]; then
        local companion
        for companion in $(printf '%s\n' "$predecessor_direction" | grep '^Full original text' | sed -n 1p | grep -o 'specs/decisions/chief-direction-[A-Za-z0-9._-]*\.md'); do
            [ -f "$predecessor_dir/$companion" ] || continue
            if [ -e "$state_dir/$companion" ]; then
                cmp -s "$predecessor_dir/$companion" "$state_dir/$companion" || { err "the successor bucket holds a different $companion than the predecessor's; move one aside and retry"; exit 1; }
                continue
            fi
            mkdir -p "$state_dir/specs/decisions"
            cp "$predecessor_dir/$companion" "$state_dir/$companion" || { err "could not copy the direction companion $companion to $state_dir"; exit 1; }
        done
    fi
    # With a rulings ledger the block is always shortened first, so the companions hold the
    # full text of every line the in-force render then leaves out; a failed write renders nothing.
    local ledger="$state_dir/specs/decisions/rulings-in-force.jsonl" dir_in_force
    dir_rc=0
    if [ -f "$ledger" ] || [ "$(printf '%s' "$predecessor_direction" | wc -c | tr -d ' ')" -gt "${CHIEF_DIRECTION_SPILL_BYTES:-12000}" ]; then
        dir_short="$(printf '%s\n' "$predecessor_direction" | compress_direction "$state_dir" "$(date +%F)")" || dir_rc=$?
        case "$dir_rc" in
            0) predecessor_direction="$dir_short" ;;
            1) ;;
            *) err "warning: could not read or write the direction companion files; carried the Current direction as it was, with its pointer" ;;
        esac
    fi
    if [ -f "$ledger" ] && [ "$dir_rc" -le 1 ]; then
        bash "$kit/rulings-in-force.sh" closed-keys --bucket "$state_dir" >&2 || err "warning: could not refresh closed-keys.txt from the Jira mirror; the render reads the file as it was"
        if dir_in_force="$(printf '%s\n' "$predecessor_direction" | bash "$kit/rulings-in-force.sh" render --bucket "$state_dir" --recent 7)" && [ -n "$dir_in_force" ]; then
            predecessor_direction="$dir_in_force"
        else
            err "warning: could not render the rulings in force from $ledger; carried the Current direction as it was"
        fi
    fi
    if [ "$CHAIN_RENAMED" -eq 1 ]; then
        local dir_old dir_left
        dir_old="$(printf '%s\n' "$predecessor_direction" | superseded_direction_paras drop)"
        if [ -n "$dir_old" ]; then
            if hist_file_append "$state_dir" "Current direction: superseded recovery paragraphs, left out by chief.sh next from $predecessor_stem" "$dir_old"; then
                dir_left="$(printf '%s\n' "$predecessor_direction" | superseded_direction_paras keep)"
                predecessor_direction="$dir_left${dir_left:+

}Superseded recovery paragraphs of this direction: $HIST_REL"
            else
                err "warning: could not write the superseded recovery paragraphs to the history file; carried the Current direction whole"
            fi
        fi
    fi
    render_template "$console_template" "$doc" \
        FLEET_MANIFEST "$successor_manifest" \
        FLEET_MANIFEST_NOTE "$manifest_note" \
        AZ_FLAGS "--acquire --lock-only" \
        LETTER "$successor_letter" \
        PREDECESSOR "$predecessor_base" \
        PREDECESSOR_HANDOFF "$predecessor_digest_ref** and the full HANDOFF **$predecessor_handoff_ref" \
        SESSION_NAME "$session" \
        INBOX "$inbox" \
        HANDOVER_ROOT "$root" \
        STATE_DIR "$state_dir" \
        REPO "$repo" \
        PREFIX "$prefix" \
        BUCKET "$bucket" \
        KIT "$kit" \
        FILL_SIGNAL "$fill_signal" \
        FILL_PERCENT "$fill_percent" \
        RELEASE_TOKEN "none yet — acquire your own at ACTION ZERO and record it here" \
        BOARD_URL "$predecessor_board" \
        TRACKER_URL "$predecessor_tracker" \
        CARRIED_LIVE_STATE "$(carried_live_state "$predecessor_live_state" "$(dirname "$doc")" "$predecessor_base"; carried_residual_must "$predecessor_doc")" \
        CARRIED_DIRECTION "$predecessor_direction" \
        MODEL "$model" \
        PROJECT "$project_doc_value"
    local seed_manifest="" read_manifest="$successor_manifest"
    if [ -f "$staged_manifest" ]; then seed_manifest="$staged_manifest"; read_manifest="$predecessor_manifest"; fi
    seed_live_fields "$doc" "$predecessor_live_state" "$predecessor_stem" "$predecessor_doc" "$seed_manifest" "$successor_letter"
    bash "$kit/queue-prune.sh" --doc "$doc" --apply >/dev/null 2>"$doc.qp" || err "warning: queue-prune.sh did not run ($(head -n 1 "$doc.qp" 2>/dev/null)); dead queue segments stay"  # swallow-ok: a failed prune is named on stderr and leaves the line as seeded
    rm -f "$doc.qp"
    cap_queue_line "$doc" "$predecessor_stem"
    check_workers_carried "$doc" "$LIVE_WORKER_ROWS" || exit 1
    local dead_rows
    dead_rows="$(dead_manifest_rows "$predecessor_manifest")"
    local must_txt="${doc%.md}.must.txt" must_added="" prune_count prune_closed prune_total printed_keys
    CHIEF_MUST_CAP=1000000 must_disposition_section "$predecessor_doc" "$(dirname "$predecessor_doc")" "$LIVE_WORKER_ROWS" "$dead_rows" "$successor_manifest" "$read_manifest" > "$doc.must"
    if grep -q '^- ' "$doc.must"; then
        if awk -v p="${must_txt##*/}" '/^Rule on each row/ && !d { print $0 " Every row, uncut, beside this doc: " p; d = 1; next } { print }' "$doc.must" > "$doc.mustfull" && cp "$doc.mustfull" "$must_txt"; then
            if ! prune_count="$(bash "$kit/priority-prune.sh" --doc "$doc" ${NEXT_DISPATCH_MIRROR:+--mirror "$NEXT_DISPATCH_MIRROR"} --count)"; then
                err "warning: priority-prune.sh could not count the closed priority keys; the Must disposition has no prune row"
                prune_count=""
            fi
            prune_closed="${prune_count%/*}"; prune_total="${prune_count#*/}"
            case "$prune_closed" in ''|*[!0-9]*|0) ;; *) must_added="- priority: $prune_closed/$prune_total keys closed; prune with an operator OK: bash $kit/priority-prune.sh --doc \"<this file>\" --apply" ;; esac
            must_cap_cut "${CHIEF_MUST_CAP:-3}" "${CHIEF_MUST_CUT:-1}" "$must_added" < "$doc.mustfull" > "$doc.must"
        else
            err "warning: could not write $must_txt; the Must disposition section carries every row"
        fi
        printed_keys="$(sed -n 's/^- operator-directed \([A-Za-z][A-Za-z0-9]*-[0-9][0-9]*\) .*/\1/p' "$doc.must" | tr '\n' ' ')"
        OPERATOR_DIRECTED_KEYS="$(printf '%s %s\n' "$OPERATOR_DIRECTED_KEYS" "$printed_keys" | tr -s ' ' '\n' | awk 'NF && !seen[$0]++' | tr '\n' ' ')"
        if awk -v mf="$doc.must" '
            /^## Current direction/ && !d { while ((getline l < mf) > 0) print l; print ""; d = 1 }
            { print }
            END { if (!d) { print ""; while ((getline l < mf) > 0) print l } }' "$doc" > "$doc.m"; then
            mv "$doc.m" "$doc" || err "warning: could not write the Must disposition section into $doc"
        else
            err "warning: could not build the Must disposition section for $doc"
        fi
    fi
    rm -f "$doc.must" "$doc.m" "$doc.mustfull"
    rulings_report_paragraph "$state_dir" > "$doc.rep"
    if [ -s "$doc.rep" ]; then
        if awk -v rf="$doc.rep" '
            /^## Current direction/ && !d { while ((getline l < rf) > 0) print l; print ""; d = 1 }
            { print }' "$doc" > "$doc.r"; then
            mv "$doc.r" "$doc" || err "warning: could not write the rulings record report into $doc"
        else
            err "warning: could not build the rulings record report for $doc"
        fi
    fi
    rm -f "$doc.rep" "$doc.r"
    carry_operator_priority "$doc" "$OPERATOR_DIRECTED_KEYS"
    precompute_action_zero "$doc"
    doc_budget_report "$doc"

    echo "doc: $doc"
    echo "session: $session"

    # Same class as the successor-doc race: a
    # plain `[ -f ]` check here is check-then-write, so two concurrent
    # `next` runs targeting DIFFERENT successor buckets but the SAME
    # predecessor (e.g. both via --doc) could both see "missing" and both
    # render, the second clobbering the first's HANDOFF. Claimed the same
    # exclusive-create way — but unlike the successor doc, losing the claim
    # here is NOT an error: an existing HANDOFF is deliberately left
    # unchanged and reported, exactly as before.
    set -C
    if : 2>/dev/null > "$predecessor_handoff"; then
        set +C
        # Every mechanically derivable field is filled here so the
        # outgoing chief writes only its judgement notes (one Edit), not
        # ~18 turns of hand derivation. Each fact fails open to "unavailable".
        local facts="$HERE/../chief-kit/handoff-facts.sh"
        local hf_legs hf_prs hf_summary hf_total hf_note hf_budget="${HANDOFF_BUDGET_BYTES:-6000}"
        hf_legs="$(bash "$facts" workers "$predecessor_doc" --repo "$repo" --root "$root")"
        hf_prs="$(bash "$facts" prs "$predecessor_doc" --repo "$repo")"
        hf_summary="$(bash "$facts" summary "$predecessor_doc" --repo "$repo")"
        local hf_pass=1 hf_wrapped hf_wrapped_bytes hf_inflight hf_inflight_bytes hf_owed hf_owed_bytes hf_chain hf_direction hf_lastgo
        hf_chain="$(chain_order_line "$predecessor_dir")"
        # The direction block is already carried into the successor doc; the HANDOFF points at it.
        hf_direction="${hf_chain:+$hf_chain

}The outgoing direction is carried verbatim in \`$successor_doc_ref\` ## Current direction when it is short; over ${CHIEF_DIRECTION_SPILL_BYTES:-12000} bytes it is carried there as one reading line per ruling, and the full text of every ruling is in the companion files named by the line of that block beginning \`Full original text\`: read them in your first turn."
        hf_lastgo="$(bash "$facts" lastgo "$predecessor_doc" --repo "$repo")"
        hf_wrapped="$(wrapped_open_prs_section "$predecessor_doc")"
        hf_wrapped_bytes="$(printf '%s\n' "$hf_wrapped" | wc -c | tr -d ' ')"
        hf_inflight="$(inflight_section "$predecessor_dir")" || hf_inflight=""  # swallow-ok: the listing fails open, it never stops a hand-over
        hf_inflight_bytes=0
        [ -z "$hf_inflight" ] || hf_inflight_bytes="$(printf '\n%s\n' "$hf_inflight" | wc -c | tr -d ' ')"
        hf_owed="$(owed_section "$predecessor_dir")"
        hf_owed_bytes=0
        [ -z "$hf_owed" ] || hf_owed_bytes="$(printf '\n%s\n' "$hf_owed" | wc -c | tr -d ' ')"
        local hf_tpl="$predecessor_handoff.tpl"
        awk '/^<!-- digest-template:/ { exit } { print }' "$handoff_template" > "$hf_tpl" || { rm -f "$hf_tpl"; err "could not split $handoff_template"; exit 1; }
        while :; do
            render_template "$hf_tpl" "$predecessor_handoff" \
                CURRENT_DIRECTION "$hf_direction" \
                HEAD_LINE "$(bash "$facts" head "$predecessor_doc" --repo "$repo")" \
                BANK_LINE "$(bash "$facts" bank "$predecessor_doc" --repo "$repo")" \
                WORKER_SESSION_LIST "$hf_legs" \
                OPEN_PRS "$hf_prs" \
                SHIFT_SUMMARY "$hf_summary" \
                QUEUE_LINE "$(bash "$facts" queue "$doc" --repo "$repo")" \
                LAST_GO "$hf_lastgo" \
                JUDGE_CALLS "$(judge_calls_now)" \
                PREDECESSOR_LETTER "$predecessor_letter" \
                LETTER "$successor_letter" \
                PREDECESSOR "$predecessor_base" \
                SUCCESSOR_DOC "$successor_doc_ref" \
                REPO "$repo" \
                BUCKET "$bucket" \
                KIT "$kit" \
                LIVE_STATE "Live state: seeded into \`$successor_doc_ref\`${LS_HISTORY_REF:+; the closed workers, prior GOs and shift notes left out of that seed are kept verbatim in \`$LS_HISTORY_REF\`}"
            [ "$hf_pass" -eq 1 ] && [ $(( $(wc -c < "$predecessor_handoff") + hf_wrapped_bytes + hf_inflight_bytes + hf_owed_bytes )) -gt "$hf_budget" ] || break
            hf_pass=2
            hf_summary="over the HANDOFF size budget — read the tail of $predecessor_doc ## Results"
            hf_lastgo="over the HANDOFF size budget — read \`last GO:\` in the Live state of \`$successor_doc_ref\`"
        done
        rm -f "$hf_tpl"
        [ -z "$hf_wrapped" ] || printf '%s\n' "$hf_wrapped" >> "$predecessor_handoff"
        [ -z "$hf_inflight" ] || printf '\n%s\n' "$hf_inflight" >> "$predecessor_handoff"
        [ -z "$hf_owed" ] || printf '\n%s\n' "$hf_owed" >> "$predecessor_handoff"
        [ -z "$orphan_gate_note" ] || printf '\n> %s\n' "$orphan_gate_note" >> "$predecessor_handoff"
        # Still over budget after the pointer pass: the remainder is the rulings,
        # the wrapped-PR list and the capped pointers, never trimmed — say so loudly.
        hf_total="$(wc -c < "$predecessor_handoff" | tr -d ' ')"
        if [ "$hf_total" -gt "$hf_budget" ]; then
            hf_note="HANDOFF over budget: $hf_total bytes (limit $hf_budget); wrapped-PR list $hf_wrapped_bytes bytes${hf_inflight:+, in-flight pointers $hf_inflight_bytes bytes}"
            printf '\n> %s\n' "$hf_note" >> "$predecessor_handoff"
            err "warning: $hf_note"
        fi
        report_handoff_placeholders "$predecessor_handoff"
        echo "handoff: $predecessor_handoff"
    else
        set +C
        # `: >` under noclobber fails for ANY reason, not just a genuine
        # collision — including a non-writable predecessor directory. Only
        # a REAL pre-existing file gets the "left unchanged" treatment; any
        # other failure means the create never happened for a real reason,
        # so this must abort (before the launch line and before any arm)
        # rather than silently claim a HANDOFF exists when it does not —
        # the successor would otherwise launch without its only required
        # read.
        if [ -f "$predecessor_handoff" ]; then
            report_handoff_placeholders "$predecessor_handoff"
            echo "handoff: $predecessor_handoff (exists — left unchanged)"
        else
            err "could not create HANDOFF at $predecessor_handoff — this is not a collision (the file does not exist); check permissions on $(dirname "$predecessor_handoff")"
            exit 1
        fi
    fi
    local dg_facts="$HERE/../chief-kit/handoff-facts.sh" dg_budget="${DIGEST_BUDGET_BYTES:-8000}" dg_tpl="$predecessor_digest.tpl.$$" dg_new="$predecessor_digest.new.$$" dg_pass=1
    local dg_workers dg_prs dg_lastgo dg_judges dg_queue dg_total dg_wrapped dg_owed dg_inflight dg_chain
    awk 'f { print } /^<!-- digest-template:/ { f = 1 }' "$handoff_template" > "$dg_tpl" || { rm -f "$dg_tpl"; err "could not split $handoff_template"; exit 1; }
    while :; do
        if [ "$dg_pass" -eq 1 ]; then
            dg_workers="$(bash "$dg_facts" workers "$predecessor_doc" --repo "$repo" --root "$root" | cap_lines 10 160 "the HANDOFF $predecessor_handoff_ref")"
            dg_prs="$(bash "$dg_facts" prs "$predecessor_doc" --repo "$repo" | cap_lines 8 160 "the HANDOFF $predecessor_handoff_ref")"
            dg_lastgo="$(bash "$dg_facts" lastgo "$predecessor_doc" --repo "$repo" | cap_lines 2 200 "the Live state of $successor_doc_ref")"
            dg_judges="$(judge_calls_now | cap_lines 4 160 "the HANDOFF $predecessor_handoff_ref")"
            dg_queue="$(bash "$dg_facts" queue "$doc" --repo "$repo" | cap_lines 2 200 "the Live state of $successor_doc_ref")"
            dg_wrapped="$(wrapped_open_prs_section "$predecessor_doc" | sed '/^## /d' | cap_lines 8 200 "the HANDOFF $predecessor_handoff_ref ## Wrapped with open PR")"
            dg_owed="$(owed_section "$predecessor_dir" | sed '/^## /d' | cap_lines 8 200 "the HANDOFF $predecessor_handoff_ref ## Owed")"
            dg_inflight="$(inflight_section "$predecessor_dir" | sed '/^## /d' | cap_lines 6 200 "the HANDOFF $predecessor_handoff_ref ## Start, plan and design in flight")"
            dg_chain="$(chain_order_line "$predecessor_dir" | cap_lines 2 4000 "the HANDOFF $predecessor_handoff_ref")"
        else
            dg_wrapped="over the digest budget — READ the HANDOFF $predecessor_handoff_ref ## Wrapped with open PR before your first dispatch"
            dg_owed="over the digest budget — READ the HANDOFF $predecessor_handoff_ref ## Owed before your first dispatch"
            dg_inflight="over the digest budget — read the HANDOFF $predecessor_handoff_ref ## Start, plan and design in flight"
            dg_chain="over the digest budget — read the HANDOFF $predecessor_handoff_ref"
            dg_workers="over the digest budget — read the HANDOFF $predecessor_handoff_ref"
            dg_prs="$dg_workers"; dg_judges="$dg_workers"
            dg_lastgo="over the digest budget — read \`last GO:\` in the Live state of $successor_doc_ref"
            dg_queue="over the digest budget — read \`queue:\` in the Live state of $successor_doc_ref"
        fi
        render_template "$dg_tpl" "$dg_new" \
            PREDECESSOR_LETTER "$predecessor_letter" \
            LETTER "$successor_letter" \
            PREDECESSOR "$predecessor_base" \
            SUCCESSOR_DOC "$successor_doc_ref" \
            HANDOFF_REF "$predecessor_handoff_ref" \
            HEAD_LINE "$(bash "$dg_facts" head "$predecessor_doc" --repo "$repo" | head -n 1 | cut -c1-200)" \
            BANK_LINE "$(bash "$dg_facts" bank "$predecessor_doc" --repo "$repo" | head -n 1 | cut -c1-200)" \
            WORKER_SESSION_LIST "$dg_workers" \
            OPEN_PRS "$dg_prs" \
            QUEUE_LINE "$dg_queue" \
            LAST_GO "$dg_lastgo" \
            JUDGE_CALLS "$dg_judges" \
            CHAIN_ORDER "${dg_chain:-none}" \
            WRAPPED_PRS "${dg_wrapped:-none}" \
            OWED "${dg_owed:-none}" \
            INFLIGHT "${dg_inflight:-none}" \
            ORPHAN_NOTE "${orphan_gate_note:-none}"
        [ "$dg_pass" -eq 1 ] && [ "$(wc -c < "$dg_new" | tr -d ' ')" -gt "$dg_budget" ] || break
        dg_pass=2
    done
    rm -f "$dg_tpl"
    dg_total="$(wc -c < "$dg_new" | tr -d ' ')"
    [ "$dg_total" -le "$dg_budget" ] || err "warning: digest over budget after the pointer pass: $dg_total bytes (limit $dg_budget); the fixed fields and paths alone exceed it"
    [ ! -d "$predecessor_digest" ] || { rm -f "$dg_new"; err "the digest destination $predecessor_digest is a directory"; exit 1; }
    if ln "$dg_new" "$predecessor_digest" 2>/dev/null; then
        rm -f "$dg_new"
        echo "digest: $predecessor_digest"
    else
        rm -f "$dg_new"
        [ -f "$predecessor_digest" ] || { err "could not create the digest at $predecessor_digest — this is not a collision (the file does not exist); check permissions on $predecessor_dir"; exit 1; }
        echo "digest: $predecessor_digest (exists — left unchanged)"
    fi
    # Resolved BEFORE the cleanup trap is cleared, so a profile
    # refusal (exit 2) removes the claimed successor doc and a retry is not
    # blocked by "successor doc already exists".
    launch_line=$(launch_cmd "$session" "$doc") || exit $?
    if [ -f "$staged_manifest" ]; then
        with_lock "$predecessor_manifest.next.lock" move_manifest_rows "$predecessor_manifest" "$staged_manifest" "$successor_manifest" "$carried_docs" || exit 1
    fi
    NEXT_STUB_DOC=""; NEXT_STUB_STAGED=""
    local load_window=1000000 load_mode="$CHIEF_CONTEXT_RESOLVED_MODE" load_record
    load_record="${HIMMELCTL_CACHE_DIR:-$HOME/.claude/himmel}/launch-logs/$predecessor_stem.log"
    if [ -f "$load_record" ] && [ -r "$load_record" ]; then
        load_mode="$(sed -n 's/^headed-arm: .* context=\([a-z0-9]*\) .*/\1/p' "$load_record" | tail -n 1)" || load_mode=""
    fi
    [ "${load_mode:-$CHIEF_CONTEXT_RESOLVED_MODE}" = 1m ] || load_window=200000
    bash "$kit/chief-load-row.sh" --bucket "$state_dir" --shift "$predecessor_stem" --next-shift "$session" \
        --workers-end "$(printf '%s' "$LIVE_WORKER_ROWS" | grep -c .)" \
        --rulings "$(verbatim_rulings "$predecessor_doc" | grep -c .)" \
        --spans-unknown "$(grep -o ':NONCE-UNKNOWN:' "$doc" | grep -c .)" \
        --reason "$REASON" --fill-percent "$fill_percent" --window "$load_window" \
        || err "warning: could not append the shift's load row to the load record in $state_dir"
    retire_manifest_rows "$predecessor_manifest" "$dead_rows"
    retire_manifest_rows "${predecessor_manifest%.json}.moved.json" "$dead_rows"
    retire_manifest_rows "$successor_manifest" "$dead_rows"
    console_metadata "$inbox"
    echo "launch: $launch_line"
    # Handover mode for the OUTGOING chief's waiter, set only now
    # that the successor doc, HANDOFF and launch line all validated. The marker
    # sits beside the predecessor's inbox (chief-wait.sh reads it): its waiter
    # keeps delivering Telegram lines but stops tick/bank/page sampling, so an
    # outgoing chief with only its relay and wrap left takes no tick wakes. Best-effort:
    # a failed write leaves the waiter as it was.
    if mkdir -p "$(dirname "$pred_inbox")" 2>/dev/null && printf '%s\n' "$session" > "$pred_inbox.handover" 2>/dev/null; then
        echo "handover-mode: $pred_inbox.handover"
        # --relay-on-live: the outgoing waiter wakes its chief once, when the successor
        # holds its lock, with the relay lines (line 1 successor session, line 2 its doc).
        # On by default (the workers' bus adopt needs the bus record relay-batch.sh sends,
        # which a hand relay never does); --no-relay-on-live opts out.
        # Written to a temp name then renamed, so the waiter never reads half a marker.
        if [ "$RELAY_ON_LIVE" -eq 1 ]; then
            if printf '%s\n%s\n' "$session" "$doc" > "$pred_inbox.relay-on-live.tmp" 2>/dev/null \
                && mv -f "$pred_inbox.relay-on-live.tmp" "$pred_inbox.relay-on-live" 2>/dev/null; then
                echo "relay-on-live: $pred_inbox.relay-on-live"
            else
                # a failed write must not leave an earlier attempt's marker armed for the old successor
                rm -f "$pred_inbox.relay-on-live"
            fi
        fi
    fi

    if [ "$ARM" -eq 1 ]; then
        do_arm "$session" "$doc" "$fill_signal" "$log" "$predecessor_handoff"
        echo "after-next: fill the HANDOFF (the successor's signal fires itself), relay (WAKE relay-on-live, else relay-batch.sh once), send RELAYED naming any worker not relayed, then run chief.sh wrap and stop"
    fi
}

case "$CMD" in
    new) cmd_new ;;
    next) cmd_next ;;
esac
