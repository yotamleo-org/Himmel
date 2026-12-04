#!/usr/bin/env bash
# stop-chief-idle-guard.sh — Stop hook.
#
# WHY: chief F ended its turn with an empty fleet, a 9-item held queue and
# `PROCEED` from the bank, and stayed dead for 58 minutes — Stop was
# unguarded (its only entry never blocked) and no monitor event starts a
# new turn in an idle interactive session. This hook is the wake path D1 in
# the ticket calls for: it blocks
# a CHIEF session's stop exactly once per turn so it is re-prompted
# instead of going structurally dead. What "outstanding work" means here is
# deliberately narrow and testable: a chief that has genuinely finished
# its shift RELEASES its queue-lock (wrap) or hands off via `/chief next`
# before ending its turn; holding the lock at Stop time, on a turn that is
# not the guard's own re-entry, IS the D1 failure mode — but ONLY when the
# fleet is empty. With one or more worker locks held, the workers
# ARE the wake path: a worker's own SendMessage back to the chief starts a
# new turn, structurally, with nothing to probe for. So this hook blocks
# exactly the zero-worker case and no other — not because it verified a wake
# path is absent there (it cannot; a Monitor arm is unobservable from
# outside the session that armed it, see tick.sh's own "tick_status is
# ALWAYS UNKNOWN" contract), but because with zero workers there is genuinely
# nothing left that could wake this chief. worker_count is a straight count
# of held `slug=` lines excluding the chief's own lock — deliberately NOT
# gated on lock freshness/age: `IDLE-HELD?` is heartbeat age, not death, and
# a worker parked on an external event (a CR slot, an operator ack) makes no
# tool calls while it waits, which is exactly the state this hook must
# still count as "alive." One more signal that IS observable: the
# chief-wait.sh waiter's heartbeat file. With no live waiter the stop
# blocks whatever the worker count (see the waiter block below).
# This hook does not inspect the held Jira/dispatch
# queue itself (out of scope per the ticket — "not in scope: changing what a
# chief does with its queue").
#
# ROUTING — sibling entry, NOT enqueued through stop-queue.mjs. stop-queue
# exists to make detached, end-of-session work non-blocking:
# every job it runs is deliberately async, and the hook that enqueues it
# returns in milliseconds having already decided ALLOW (see its own header
# comment: "EXIT CODE IS THE FALLBACK SIGNAL... never 2"). This hook's whole
# job is the opposite — it must hand Claude Code a synchronous
# `{"decision":"block",...}` on stdout BEFORE the turn actually ends, so it
# is wired as its own Stop entry next to (not through) stop-queue.mjs.
#
# CHIEF DETECTION — best-effort, via queue-lock.sh's persisted-token
# mechanism: the chief's queue-lock is acquired by
# chief.sh, a launcher script that exits before the actual `claude`
# process starts, so the lock's owner.json never carries this session's id
# and there is no other artifact tying "this session" to "that lock" a Stop
# hook can read. What queue-lock.sh DOES persist, keyed on
# sha256("$CLAUDE_CODE_SESSION_ID|<handover-path>"), under
# `${XDG_RUNTIME_DIR}/himmel-queue-lock/`, is a per-session, per-document
# token file written on every acquire/heartbeat/release THIS session made
# (queue-lock.sh's own comment on `_ql_token_persist`: "best-effort ON
# PURPOSE"). Recomputing that digest for the Stop payload's `session_id`
# against every held `*-chief` / `*-console` lock and checking whether the file exists
# is the same best-effort signal, one layer up — a false negative here just
# allows the stop (fail-open), it never blocks one it should not.
#
# FAIL-OPEN CONTRACT: every step below that cannot positively confirm
# "chief session, first stop this turn, lock still held" allows the stop.
# A malformed or missing payload, an unresolvable handover root, an
# unreadable/corrupt lock dir, a missing sha256 tool, a `usage-preflight.sh`
# or `queue-lock.sh status --sweep` that fails or hangs — all of these
# `exit 0` with NO stdout, which Claude Code reads as allow. The block JSON
# is built and printed only as the LAST statement, once every input it
# depends on has already succeeded — nothing partial is ever emitted. Every
# subprocess this hook shells out to (`git`, `usage-preflight.sh`,
# `queue-lock.sh status --sweep`) is wrapped with a hard `timeout` so a
# hung dependency degrades to "allow" rather than trapping the session.
set -u

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO="$(cd "$HERE/../.." && pwd)"
GUARD_TIMEOUT_SECS="${HIMMEL_STOP_GUARD_TIMEOUT:-8}"
GUARD_DEADLINE_EPOCH=$(( $(date +%s) + GUARD_TIMEOUT_SECS ))
BANK_PREFLIGHT_SH="${HIMMEL_STOP_GUARD_USAGE_PREFLIGHT:-$REPO/scripts/lib/usage-preflight.sh}"
QUEUE_LOCK_SH="${HIMMEL_STOP_GUARD_QUEUE_LOCK:-$REPO/scripts/handover/queue-lock.sh}"

_bounded() {
    if command -v timeout >/dev/null 2>&1; then
        local remaining
        remaining=$(( GUARD_DEADLINE_EPOCH - $(date +%s) ))
        [ "$remaining" -ge 1 ] || remaining=1
        timeout "$remaining" "$@"
    else
        "$@"
    fi
}

# shellcheck disable=SC1091
if . "$HERE/../lib/load-dotenv.sh" 2>/dev/null; then load_dotenv HANDOVER_DIR 2>/dev/null || true; fi
# shellcheck source=../lib/handover-path.sh
. "$HERE/../lib/handover-path.sh" 2>/dev/null || exit 0

payload=""
IFS= read -r -t 5 -d '' payload

[ -n "$payload" ] || exit 0

case "$payload" in
    *'"stop_hook_active"'*)
        stop_active_match="$(printf '%s' "$payload" | grep -E '"stop_hook_active"[[:space:]]*:[[:space:]]*true')"
        [ -z "$stop_active_match" ] || exit 0
        ;;
esac

_hp_json_field "$payload" session_id
session_id="$_HP_FIELD"
[ -n "$session_id" ] || exit 0

# shellcheck disable=SC2016  # $1 is meant for the inner bash -c, not this shell
root="$(_bounded bash -c '. "$1/../lib/handover-path.sh" 2>/dev/null && handover_root 2>/dev/null' _ "$HERE")" || exit 0
[ -n "$root" ] || exit 0

lockdir_root="$root/.locks/queue"
[ -d "$lockdir_root" ] || exit 0

digest_of() {
    if command -v sha256sum >/dev/null 2>&1; then
        printf '%s' "$1" | sha256sum | cut -d' ' -f1
    elif command -v shasum >/dev/null 2>&1; then
        printf '%s' "$1" | shasum -a 256 | cut -d' ' -f1
    fi
}

token_dir="${XDG_RUNTIME_DIR:-/tmp}/himmel-queue-lock"

chief_doc=""
for lockdir in "$lockdir_root"/*-console.lock "$lockdir_root"/*-chief.lock; do
    [ -d "$lockdir" ] || continue
    [ -f "$lockdir/owner.json" ] || continue
    owner_raw="$(cat "$lockdir/owner.json" 2>/dev/null)" || continue
    _hp_json_field "$owner_raw" handover
    candidate_doc="$_HP_FIELD"
    [ -n "$candidate_doc" ] || continue
    candidate_doc="${candidate_doc//\\//}"
    digest="$(digest_of "$session_id|$candidate_doc")"
    [ -n "$digest" ] || continue
    token_match=0
    for tokfile in "$token_dir/$digest".*; do
        [ -f "$tokfile" ] && token_match=1
    done
    if [ "$token_match" -eq 1 ]; then
        chief_doc="$candidate_doc"
        break
    fi
done

[ -n "$chief_doc" ] || exit 0

bank_err_file="$(mktemp "${TMPDIR:-/tmp}/stop-chief-idle-guard-bank.XXXXXX" 2>/dev/null)" || exit 0
bank_token="$(_bounded env CADENCE_USAGE_WORKER=stop-chief-idle-guard bash "$BANK_PREFLIGHT_SH" 2>"$bank_err_file")"
bank_rc=$?
bank_fleet_line="$(grep -m1 '^bank-preflight: FLEET ' "$bank_err_file" 2>/dev/null)"
rm -f "$bank_err_file" 2>/dev/null
[ "$bank_rc" -eq 0 ] || exit 0
[ -n "$bank_token" ] || exit 0
[ -n "$bank_fleet_line" ] || bank_fleet_line="bank-preflight: FLEET unavailable"
bank_fleet_line="${bank_fleet_line#bank-preflight: }"

sweep_out="$(_bounded bash "$QUEUE_LOCK_SH" status --sweep "$root" 2>/dev/null)"
sweep_rc=$?
case "$sweep_rc" in
    0|20) ;;
    *) exit 0 ;;
esac

worker_count=0
worker_names=""
while IFS= read -r line; do
    case "$line" in
        slug=*-console\ *|slug=*-chief\ *) continue ;;
        slug=*status=STALE-DEAD*) continue ;;
        slug=*)
            worker_count=$((worker_count + 1))
            worker_slug="${line#slug=}"
            worker_slug="${worker_slug%% *}"
            worker_names="${worker_names:+$worker_names, }$worker_slug"
            ;;
    esac
done <<SWEEP
$sweep_out
SWEEP
[ -n "$worker_names" ] || worker_names="none"

chief_doc_name="${chief_doc##*/}"

WAITER_MAX_AGE_SECS=300
waiter_live=1
waiter_note=""
bridge_root="${BRIDGE_ROOT:-}"
[ -n "$bridge_root" ] || [ -z "${HOME:-}" ] || bridge_root="$HOME/.claude/handover/bridge"
if [ -n "$bridge_root" ]; then
    waiter_live=0
    hb_file="$bridge_root/consoles/$chief_doc_name.wait"
    hb_epoch=""; hb_pid=""; hb_state=""
    if [ -r "$hb_file" ]; then
        read -r -a hb_words < "$hb_file"
        for kv in ${hb_words[@]+"${hb_words[@]}"}; do
            case "$kv" in
                hb=*) hb_epoch="${kv#hb=}" ;;
                pid=*) hb_pid="${kv#pid=}" ;;
                state=*) hb_state="${kv#state=}" ;;
            esac
        done
    fi
    hb_ok=1
    case "$hb_epoch" in ''|*[!0-9]*) hb_ok=0 ;; esac
    if [ "$hb_ok" -eq 1 ] && { [ "${#hb_epoch}" -gt 12 ] || [ "$((10#$hb_epoch))" -eq 0 ]; }; then hb_ok=0; fi
    case "$hb_pid" in ''|*[!0-9]*) hb_ok=0 ;; esac
    case "$hb_ok" in
        0) waiter_note="no valid waiter heartbeat at $hb_file" ;;
        *)
            hb_age=$(( $(date +%s) - 10#$hb_epoch ))
            case "$hb_state" in
                waiting|sampling)
                    if [ "$hb_age" -lt -60 ]; then
                        waiter_note="waiter heartbeat is $(( -hb_age ))s in the future"
                    elif [ "$hb_age" -gt "$WAITER_MAX_AGE_SECS" ]; then
                        waiter_note="waiter heartbeat is ${hb_age}s old (state=$hb_state)"
                    elif ! kill -0 "$hb_pid" 2>/dev/null; then
                        waiter_note="waiter pid $hb_pid is not alive"
                    else
                        waiter_live=1
                    fi
                    ;;
                *) waiter_note="waiter state=${hb_state:-unknown}, not waiting" ;;
            esac
            ;;
    esac
fi

[ "$worker_count" -eq 0 ] || [ "$waiter_live" -eq 0 ] || exit 0

waiter_clause=""
[ "$waiter_live" -eq 1 ] || waiter_clause=" No live chief-wait.sh waiter is armed ($waiter_note): re-arm it with the Monitor --stream arm if your approved waiter mode is stream (chief doc ACTION ZERO step 10), otherwise with Bash run_in_background, before ending the turn, or Telegram lines and tick changes will not wake you. Do not re-arm blindly: after STOPPED, a refusal or a waiter-error, read docs/handover/chief-sections/waiter.md first."

reason="Chief stop guard: this session still holds the queue-lock on $chief_doc_name — ending the turn now would leave it structurally dead (no Stop hook, no monitor event, starts a new one).$waiter_clause Before stopping: dispatch the next queued item, verify a READY PR, or run \`/chief next --arm\` to hand off. State read at this stop — $bank_fleet_line; bank: $bank_token; worker locks held ($worker_count): $worker_names."

_hp_json_escape "$reason"
printf '{"decision":"block","reason":"%s"}\n' "$_HP_ESC"
exit 0
