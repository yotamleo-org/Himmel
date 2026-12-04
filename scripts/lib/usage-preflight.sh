#!/usr/bin/env bash
# usage-preflight.sh — the bank guard and the fleet-size cap.
# Pre-run guard for scheduled workers.
#
# Prints ONE verdict token to stdout; diagnostics to stderr; a row to the
# ledger; ALWAYS exits 0. Callers branch on the TOKEN, never the exit code
# — a non-zero exit is indistinguishable from a crash to the schtasks/cron
# wrapper, and the fail-open verdicts must not look like failures. Tokens:
# PROCEED, SKIPPED-BANK, SKIPPED-FLEET, BANK-STALE, BANK-UNKNOWN.
#
# extra_usage is NOT thresholded: it is paid overflow that engages when a
# primary is exhausted, so high extra_usage with low primaries means the
# bank is HEALTHY. Diagnostics only.
#
# the fleet-size cap runs FIRST, ahead of any bank fetch —
# concurrency, not bank exhaustion, burned the fleet on 2026-09-07.
# See the FLEET_CAP block below for the count/bypass
# contract.
#
# the fleet cap's REFUSAL (SKIPPED-FLEET) only fires when the
# caller sets CADENCE_USAGE_LAUNCH=1, declaring an actual arm/launch intent
# (arm-resume.sh, headed-arm-worker.sh). A plain bank READ — hermes-critic.sh's
# /pr-check pass, bank-monitor, the statusline/hook-smoke test suites — gets
# the same bank verdict and the same informational FLEET line (printed
# unconditionally either way), but is never itself refused by the fleet cap:
# it never launches anything, so cap-driven concurrency has nothing to do
# with it.
set -u
# refuse a chokepoint seam that differs from the session's launch env.
# Parameter expansion, not dirname: a PATH-shadowed dirname must not pick
# what is sourced before the seam guard.
case "${BASH_SOURCE[0]}" in */*) _csg_dir="${BASH_SOURCE[0]%/*}" ;; *) _csg_dir=. ;; esac
_csg_lib="$_csg_dir/chokepoint-seam-guard.sh"
# shellcheck source=scripts/lib/chokepoint-seam-guard.sh
# shellcheck disable=SC1091
if ! { [ -r "$_csg_lib" ] && . "$_csg_lib"; }; then
    echo "usage-preflight.sh: cannot load $_csg_lib - refusing" >&2
    exit 96
fi
chokepoint_seam_guard scripts/lib/usage-preflight.sh || exit 96

_FLEET_ENTRY_ENV=()
_FLEET_ENTRY_NAMES=" "
for _fe_n in $(compgen -e); do
  case "$_fe_n" in _FLEET_READMIT_N|_FLEET_ADMIT_T0) continue ;; esac
  _FLEET_ENTRY_ENV+=("$_fe_n=${!_fe_n}")
  _FLEET_ENTRY_NAMES="$_FLEET_ENTRY_NAMES$_fe_n "
done
_FLEET_ENTRY_ARGS=(${1+"$@"})
_FLEET_BUDGET="${FLEET_ADMIT_LAUNCH_WAIT_SECS:-90}"
case "$_FLEET_BUDGET" in ''|*[!0-9]*|????*) _FLEET_BUDGET=90 ;; esac
_FLEET_BUDGET=$((10#$_FLEET_BUDGET))
[ "$_FLEET_BUDGET" -le 120 ] || _FLEET_BUDGET=90
_fleet_t0_now=$(date +%s)
_fleet_t0_in="${_FLEET_ADMIT_T0:-}"
case "$_fleet_t0_in" in ''|*[!0-9]*|???????????*) _fleet_t0_in="" ;; esac
if [ -n "$_fleet_t0_in" ] && [ "$((10#$_fleet_t0_in))" -le "$_fleet_t0_now" ] &&
   [ "$((10#$_fleet_t0_in))" -ge $((_fleet_t0_now - _FLEET_BUDGET - 5)) ]; then
  _FLEET_ADMIT_T0=$((10#$_fleet_t0_in))
else
  case "${_FLEET_READMIT_N:-}" in
    1|2) _FLEET_ADMIT_T0=$((_fleet_t0_now - _FLEET_BUDGET)) ;;
    *) _FLEET_ADMIT_T0=$_fleet_t0_now ;;
  esac
fi

REPO="$(cd "$(dirname "$0")/../.." && pwd)"
PREFLIGHT_LIB="$(cd "$(dirname "$0")" && pwd)"
PRODUCER="${CADENCE_USAGE_PRODUCER:-$REPO/scripts/statusline/usage-cache-producer.sh}"
MAX_PCT="${CADENCE_USAGE_MAX_PCT:-100}"
MAX_AGE="${CADENCE_USAGE_MAX_AGE:-600}"
# MUST match the producer + every shipped consumer. CLAUDE_USAGE_CACHE is the
# producer's own knob; USAGE_CACHE_FILE does not exist.
CACHE="${CADENCE_USAGE_CACHE:-${CLAUDE_USAGE_CACHE:-/tmp/claude/statusline-usage-cache.json}}"
# Home dir, NOT the checkout: $REPO/.himmel/cadence-ledger.jsonl is not
# gitignored, so nightly runs would grow an untracked file inside the primary
# checkout on main. $HOME/.himmel is where flow-run-ledger.sh already writes.
LEDGER="${CADENCE_USAGE_LEDGER:-${HOME:-/tmp}/.himmel/cadence-ledger.jsonl}"
case "$LEDGER" in
  */*) LEDGER_DIR=${LEDGER%/*}; [ -n "$LEDGER_DIR" ] || LEDGER_DIR=/ ;;
  *) LEDGER_DIR=. ;;
esac
WORKER="${CADENCE_USAGE_WORKER:-unknown}"
# whether THIS call declares an actual arm/launch intent. The
# fleet-size cap below exists to refuse a NEW arm when the fleet is already
# at CAP — it has no business refusing a plain bank READ (a
# `/pr-check` critic pass, a statusline probe, a hook-smoke test) that never
# launches anything. Only a caller that is about to actually spawn a worker
# (arm-resume.sh, headed-arm-worker.sh) sets this. The informational FLEET line
# below still prints unconditionally either way — only the refusal is gated.
LAUNCH_INTENT="${CADENCE_USAGE_LAUNCH:-}"
# which bank this worker parks on. native (default) is the
# existing Claude five_hour/seven_day check below; claudex parks on the
# codex weekly bank instead (scripts/lanes/usage-status.ts's "claudex" row) —
# a claudex worker must never be refused by the Claude subscription bank, a
# different bucket entirely.
LANE="${CADENCE_USAGE_LANE:-${WORKER_SESSION_LANE:-native}}"

is_num() { case "$1" in ''|*[!0-9.]*) return 1 ;; *.*.*) return 1 ;; *[0-9]*) return 0 ;; *) return 1 ;; esac; }
is_int() { case "$1" in ''|*[!0-9]*) return 1 ;; *) return 0 ;; esac; }

lift=false
lift_followed=false
emit() {
  local burst_json=""
  [ -d "$LEDGER_DIR" ] || mkdir -p "$LEDGER_DIR" 2>/dev/null
  degraded=false; [ "$usable" -eq 1 ] && degraded=true
  [ "$usable" -eq 0 ] && [ "$1" = BANK-UNKNOWN ] && degraded=true
  # $WORKER is caller-controlled and lands inside a JSON string — a
  # newline would split the record and a control character, quote or backslash
  # would make it invalid JSONL. Control characters become `?` (the ps view's own
  # convention), then `\` and `"` are escaped.
  _worker_json="$(printf '%s' "$WORKER" | LC_ALL=C tr -c '[:print:]' '?' | sed -e 's/\\/\\\\/g' -e 's/"/\\"/g')"
  # fh/sd come straight from the cache JSON and age from arithmetic: a value that
  # is not a plain number (a quote or brace from a hostile/corrupt cache) is
  # blanked so it cannot break the row. age is signed (a future stamp).
  _fh_json="${fh:-}"; is_num "$_fh_json" || _fh_json=""
  _sd_json="${sd:-}"; is_num "$_sd_json" || _sd_json=""
  _age_json="${age:-}"; is_int "${_age_json#-}" || _age_json=""
  if [[ ${2:-} =~ ^0*((0|[123456789][0123456789]*)([.][0123456789]+)?)$ ]]; then
    printf -v burst_json ',"burst_base":%s' "${BASH_REMATCH[1]}"
  fi
  printf '{"ts":"%s","worker":"%s","verdict":"%s","five_hour":"%s","seven_day":"%s","age":"%s","degraded":%s,"lift":%s,"lift_followed":%s%s}\n' \
    "$(date -u +%Y-%m-%dT%H:%M:%SZ)" "$_worker_json" "$1" "$_fh_json" "$_sd_json" "$_age_json" "$degraded" "${lift:-false}" "${lift_followed:-false}" "$burst_json" \
    >> "$LEDGER" 2>/dev/null
  printf '%s\n' "$1"
  exit 0
}
fh=""; sd=""; age=""; usable=0

# The family gate precedes all cap overrides and applies equally to API lanes.
_managed_scope=''
if [ "$LAUNCH_INTENT" = 1 ]; then
  if ! _managed_scope=$(python3 -I "$PREFLIGHT_LIB/fleet_runtime.py" check \
      --doc "${FLEET_LAUNCH_DOC:-${WORKER_SESSION_DOC:-}}" --manifest "${FLEET_LAUNCH_MANIFEST:-}"); then
    echo 'bank-preflight: fleet-paused (managed control unavailable or paused)' >&2
    emit SKIPPED-FLEET
  fi
elif [ -n "${FLEET_LAUNCH_DOC:-}" ]; then
  # shellcheck source=scripts/lib/timeout-bin.sh
  . "$PREFLIGHT_LIB/timeout-bin.sh" 2>/dev/null || _TIMEOUT_BIN=""
  _fleet_read_why=''
  if [ -z "${_TIMEOUT_BIN:-}" ]; then
    _fleet_read_why='no timeout binary'
  else
    _fleet_read=$("$_TIMEOUT_BIN" 5 env -u FLEET_LAUNCH_WORKER_INTENT -u FLEET_LAUNCH_ATTEMPT python3 -I "$PREFLIGHT_LIB/fleet_runtime.py" resolve --doc "$FLEET_LAUNCH_DOC" --manifest "${FLEET_LAUNCH_MANIFEST:-}" 2>/dev/null)
    _fleet_read_rc=$?
    case "$_fleet_read_rc" in
      0)
        case "$(printf '%s\n' "$_fleet_read" | jq -r '.managed' 2>/dev/null)" in
          true)
            if [ -n "$(printf '%s\n' "$_fleet_read" | jq -r '.slots // empty' 2>/dev/null)" ]; then
              _managed_scope="$_fleet_read"
            else
              _fleet_read_why='no slots'
            fi ;;
          false) ;;
          *) _fleet_read_why='unparseable output' ;;
        esac ;;
      10) _fleet_read_why='runtime refused' ;;
      124) _fleet_read_why='timeout' ;;
      *) _fleet_read_why="exit $_fleet_read_rc" ;;
    esac
  fi
  [ -z "$_fleet_read_why" ] || echo "bank-preflight: family target not read ($_fleet_read_why) — counted as an unmanaged read" >&2
fi

# fleet-size cap. Concurrency, not bank exhaustion, burned the
# fleet on 2026-09-07 (9-11 workers exhausted a week's bucket in
# under 48h) — this refuses a new arm when the fleet is already at CAP,
# structurally, ahead of any bank fetch. Printed on EVERY call regardless of
# outcome, so the chief tick always shows FLEET n/CAP.
#
# CAP is gate policy (HIMMEL_FLEET_CAP): load_policy reads it from
# ~/.himmel/config.json .policy, then the primary checkout's legacy .env, and
# ignores the process env, so a wrapper cannot raise it. Default 4 — a
# PROVISIONAL cap well under the 9-11 that burned a week's usage bucket in
# under 48h, not a derived sustainable figure (no per-session burn
# rate has been measured; see docs/internals/lane-calibration.md). A failed
# read keeps the default, the conservative side.
# shellcheck source=scripts/lib/load-dotenv.sh
# shellcheck disable=SC1091
. "$REPO/scripts/lib/load-dotenv.sh"
# pin the legacy .env to bank-preflight's OWN checkout, never the caller's CWD
# repo (with no --root it resolves via the process CWD's git repo, which a
# launcher run from an unrelated bucket -- e.g. the luna vault -- silently
# swaps in, finding no HIMMEL_FLEET_CAP there).
if load_policy --root "$(_load_dotenv_primary_for "$REPO")" HIMMEL_FLEET_CAP; then
  FLEET_CAP="${HIMMEL_FLEET_CAP:-4}"
else
  FLEET_CAP=4
fi
is_int "$FLEET_CAP" || FLEET_CAP=4
if [ -n "$_managed_scope" ] && [ "$(printf '%s\n' "$_managed_scope" | jq -r .managed)" = true ]; then
  _managed_target=$(printf '%s\n' "$_managed_scope" | jq -r .target)
  if [ "$FLEET_CAP" -gt "$_managed_target" ]; then
    _fleet_cap_source="bank-preflight: cap-source=family-target target=$_managed_target policy-cap=$FLEET_CAP"
    FLEET_CAP="$_managed_target"
  fi
  FLEET_CAP_OK=''
fi

# FLEET_PS_CMD (test seam, default: ps -eo pid=,args=) — headerless PID +
# full argv per process, so each CANDIDATE pid's own comm can be confirmed
# below. FLEET_PROC (test seam, default: /proc) — procfs root the comm
# check reads from. When set, FLEET_PS_CMD is invoked QUOTED as a single
# executable path (codex-2, 5th panel round: an unquoted override
# word-splits a stub path containing a space, e.g. a $TMPDIR with one) —
# only the built-in default's own flags need word-splitting.
#
# CR review findings fixed together here (all apply to what counts as a
# "candidate" line, or to what happens when the census itself is
# unavailable — one coherent rewrite closes all four):
# the old `claude .* -n (HIMMEL|LUNA)-` pattern
#     required TWO separate whitespace runs between "claude" and "-n", so
#     a session launched with no other argument (`claude -n HIMMEL-x
#     ...`) was never counted — an undercount that lets the fleet exceed
#     the cap silently.
# An argv-text match alone also matches a WRAPPER
#     process (e.g. konsole, whose own argv literally embeds the full
#     `claude ... -n NAME ...` command it launched as text — the exact
#     shape headed-arm.sh uses) — double-counting one real worker as two and
#     refusing launches prematurely.
# An up-front "does the procfs ROOT exist" check
#     still silently drops EVERY candidate on a host where the directory
#     exists but INDIVIDUAL comm files are not (a partial/unsupported
#     procfs, e.g. some Git Bash configurations) — the exact same
#     silent-zero mistake it was meant to fix, just triggered a different
#     way.
# The FLEET_CAP_OK bypass check is fixed
#     separately, below.
# Decide PER CANDIDATE, not once for the whole host —
#     see the per-candidate fallback in the loop below.
# A FAILED process-enumeration command (ps missing,
#     an unsupported FLEET_PS_CMD) is indistinguishable from "genuinely
#     zero matching processes" unless the exit code is captured
#     explicitly — both otherwise produce empty output, so a broken
#     census silently read as an EMPTY fleet and permitted every launch.
#
# The fix drops the "claude" text requirement from the argv pattern
# entirely (comm confirmation makes it redundant, closing codex-1/round-1
# and codex-3/round-1 together), captures the census command's own exit
# code BEFORE ever filtering its output (closing codex-3/round-3), and
# falls back to trusting the argv match — never to silently discarding a
# candidate — whenever an individual comm read is inconclusive (closing
# codex-2/round-2 and round-3 together). This mirrors headed-arm.sh's own
# session_confirmed(): a launcher whose argv quotes the claude command is
# not itself a claude session, and an indeterminate answer must never be
# reported as a clean, confirmed one.
# codex-2 (CR review, 5th panel round, Suggestion): unquoted expansion of
# FLEET_PS_CMD word-splits an override path that contains a space (e.g. a
# $TMPDIR with one). The DEFAULT genuinely needs word-splitting (it is a
# command plus flags); an override is a single executable path and must
# be quoted. Branch on which one this run has instead of disabling
# SC2086 for both.
# _fleet_lane_of <pid>: names the lane a fleet candidate
# belongs to, for the FLEET line only — never gates the cap itself (that
# stays total-count, below). Reads the candidate's own /proc/<pid>/environ
# (NUL-separated) for the claudex launch env's CLAUDEX_LANE_OK=1 marker
# (headed-arm-worker.sh --lane claudex exports it via HEADED_ARM_LAUNCHER_ENV,
# which reaches the launched process's real environment through konsole's
# `-e env ... NAME=VALUE ...`). An unreadable/missing environ (permissions,
# a process that already exited) falls back to "native" — the safe default,
# since misnaming one line's lane label is cosmetic, unlike misjudging the
# cap.
_fleet_lane_of() {
  local envtxt lane
  envtxt=$(tr '\0' '\n' < "${FLEET_PROC:-/proc}/$1/environ" 2>/dev/null)
  if printf '%s\n' "$envtxt" | grep -x 'CLAUDEX_LANE_OK=1' >/dev/null; then
    echo claudex
    return
  fi
  lane=$(printf '%s\n' "$envtxt" | sed -n 's/^WORKER_SESSION_LANE=//p' | tail -n 1)
  if [ "$lane" = openrouter ]; then echo openrouter; else echo native; fi
}

# atomic admission + reservation, closing the TOCTOU race where
# two arms (or one arm racing another) both observe the fleet under-cap and
# both proceed. Mirrors headed-arm.sh's own claim-lock DISCIPLINE (not its
# code): claim the admission critical section by atomic `mkdir` (this repo's
# convention — claim by atomic mkdir, never scan-then-create); a stale
# holder is reclaimed by mv-then-verify (rename to a private victim path,
# then check its stamp still matches what was observed before the rename),
# never a naive rm+mkdir — two reclaimers racing on the same stale lock must
# never let the second one delete the first one's brand-new claim (the
# r2-codex-1 CRITICAL in headed-arm.sh's own CR history).
_fleet_admit_stamp_or_fail() { # _fleet_admit_stamp_or_fail <admit-dir>
  date +%s > "$1/acquired" 2>/dev/null
}
# a rename displaces WHATEVER currently occupies "$admit", not the
# stale entry the reclaimer observed, so mv-then-verify alone leaves `.admit`
# absent between a mismatched reclaimer's rename and its restore — a fourth
# party's ordinary `mkdir` claim wins that window and two callers hold the lock
# at once. Every actor that can DISPLACE an existing "$admit" (a steal, or a
# release) therefore serialises on a gate, "$admit.reclaim" (an atomic-mkdir
# mutex, this file's one primitive), and the stamp check runs UNDER the gate
# BEFORE any rename: a mismatched reclaimer returns without touching "$admit".
# Fresh claims never take the gate — they only ever succeed on an ABSENT admit.
# The gate is dot-prefixed on purpose: the reservation census/prune pass below
# globs "$SLOTS"/*/ with no dotglob, and that is the ONLY thing keeping a gate
# (or any `.admit.*` debris) from being counted as a fleet reservation.
# FLEET_ADMIT_TEST_HOOK (test seam, default unset = off): a single command word
# invoked as `<hook> <point> <path>` at named interleaving points, so a suite
# can force the exact race deterministically; production never sets it.
_fleet_admit_hook() { # _fleet_admit_hook <point> <path>
  [ -n "${FLEET_ADMIT_TEST_HOOK:-}" ] && "$FLEET_ADMIT_TEST_HOOK" "$1" "$2"
  return 0
}
# _fleet_gate_take <gate> -> 0 held (fenced + stamped + pid recorded), 1
# busy/refused. On 0, _fleet_gate_fence names this holder's FENCE — read it
# straight after the call; it is the holder's proof of ownership (below).
# The gate is held for milliseconds, so it is breakable by AGE alone
# (FLEET_ADMIT_GATE_STALE_SECS, default 5) — deliberately NOT by `kill -0` on
# its pid: a reused pid must not wedge every reclaim and every release. An
# unreadable stamp (a crash between the mkdir and the stamp write) is stamped
# in place and reported busy once so it ages out. A break follows the same
# rename-then-verify discipline as the steal below: rename the orphan to a
# private path, then re-read ITS stamp — if a concurrent breaker already
# replaced it with a fresh gate, our rename just displaced THAT live gate, so
# put it back (create-based, never a nesting mv) and lose.
# — fencing. An age lease alone cannot stop a holder PAUSED past the
# age (SIGSTOP, VM suspend) from resuming after its gate was broken and acting
# on a successor's state. The fence is a uniquely named directory the holder
# creates INSIDE the gate it took, and every destructive rename a holder does
# targets a path THROUGH it (`mv "$admit" "$fence/victim"`). Breaking a gate
# renames it away to a private victim path, and nothing ever puts a fence back
# (a break's restore copies only `acquired`/`pid`), so the rename itself is the
# fence check: resolved by name it fails with ENOENT once the gate is not ours
# — no userspace check-then-act gap for a pause to land in. What is left is a
# rename that resolved its fence BEFORE the break (a pre-resolved rename): its
# fence is still alive inside the victim, and from the break's `mv` the gate
# name is re-takeable. So every holder, before it may hold, deletes every
# `.broken.` victim of its gate — killing those fences — and refuses if any
# survives. No successor can steal or claim before that, and
# rename(2) locks its destination parent: it either completes before the
# delete (moving the stale admit its holder verified; no successor has touched
# the admit yet) or finds the fence dead and fails ENOENT (Linux; probed via
# renameat into a removed dirfd). The break has ONE step that resolves the
# gate by name (the `mv`); everything after it acts on the private victim, so
# a breaker paused anywhere cannot act on two gate generations — a `mv` that
# moved a younger generation than the one it aged out is caught by the stamp
# re-read, and its fences die by the same successor-side delete. This replaces
# the earlier in-place fence kill: that kill held the name while
# the fences died, but it resolved the gate by name in three steps, and a
# double pause spread them over two generations. The trade: the fence kill
# moved from the breaker to the next holder, which also sweeps a crashed
# breaker's victim, and an undeletable victim refuses every take (fail-closed)
# until it is removed.
# That is why this is a
# fence-by-path, not a generation number re-read before the mv: a re-read is
# still followed by a separate mv, and the pause can land between them.
# The one gap left is creating the fence itself: a holder paused between its
# `mkdir "$gate"` and its `mkdir "$fence"` can resume after its gate was broken
# and drop its fence into a SUCCESSOR's gate, or into the victim. Hence the
# sole-fence check: after creating its fence each actor lists the gate BY NAME,
# and holds only if its own fence is the only one there. Two actors in one
# gate each create-then-list, so the one that creates second always sees both
# — at most one ever passes (both failing is fine: a refusal, and the gate
# ages out). A fence that landed in a victim is not in the named gate, so its
# check fails; one created after the `mv` lands in a successor's gate (two
# fences, refuses) or nowhere (ENOENT). Every branch refuses: over-count only.
_fleet_gate_take() {
  local gate="$1" held_at victim seen fence rm_pid rm_ticks rm_secs
  if ! mkdir "$gate" 2>/dev/null; then
    held_at="$(cat "$gate/acquired" 2>/dev/null)" || held_at=""
    case "$held_at" in
      ''|*[!0-9]*) date +%s > "$gate/acquired" 2>/dev/null; return 1 ;;
    esac
    [ $(( $(date +%s) - held_at )) -ge "${FLEET_ADMIT_GATE_STALE_SECS:-5}" ] || return 1
    _fleet_admit_hook gate-break "$gate"
    # The one by-name step: the victim's fences are killed by the
    # next holder's sweep below, before it can hold.
    victim="$gate.broken.$$.$RANDOM"
    mv "$gate" "$victim" 2>/dev/null || return 1
    seen="$(cat "$victim/acquired" 2>/dev/null)" || seen=""
    if [ "$seen" != "$held_at" ]; then
      if mkdir "$gate" 2>/dev/null; then
        cp -p "$victim/acquired" "$gate/acquired" 2>/dev/null
        cp -p "$victim/pid" "$gate/pid" 2>/dev/null
      fi
      rm -rf "$victim" 2>/dev/null
      return 1
    fi
    rm -rf "$victim" 2>/dev/null
    mkdir "$gate" 2>/dev/null || return 1
  fi
  _fleet_admit_hook gate-made "$gate"
  fence="$gate/fence.$$.$RANDOM"
  mkdir "$fence" 2>/dev/null || return 1
  if ! _fleet_gate_sole "$gate" "$fence"; then
    rm -rf "$fence" 2>/dev/null
    return 1
  fi
  # Kill every broken generation's fences before holding; one
  # that survives (EACCES/EIO) refuses the take — fail-closed.
  # Only when debris exists, and bounded: a wedged filesystem must not stall
  # the take. An rm still running at the deadline is abandoned, its victim
  # survives, and the loop below refuses (fail-closed).
  for victim in "$gate".broken.*; do
    if [ -e "$victim" ]; then
      ( rm -rf "$gate".broken.* >/dev/null 2>&1 ) &
      rm_pid=$!
      rm_ticks=0
      rm_secs="${FLEET_ADMIT_BROKEN_RM_SECS:-5}"
      case "$rm_secs" in ''|*[!0-9]*) rm_secs=5 ;; esac
      while kill -0 "$rm_pid" 2>/dev/null; do
        if [ "$rm_ticks" -ge $(( 10#$rm_secs * 10 )) ]; then
          kill "$rm_pid" 2>/dev/null
          break
        fi
        sleep 0.1
        rm_ticks=$((rm_ticks + 1))
      done
      break
    fi
  done
  for victim in "$gate".broken.*; do
    if [ -e "$victim" ]; then
      _fleet_gate_drop "$gate" "$fence"
      return 1
    fi
  done
  if _fleet_admit_stamp_or_fail "$gate" && printf '%s\n' "$$" > "$gate/pid" 2>/dev/null; then
    _fleet_gate_fence="$fence"
    return 0
  fi
  # Fenced like every other gate removal: a stamp that failed
  # because a breaker moved the gate away must not delete the successor's gate
  # that now owns the name. A real write failure leaves our fence in place, so
  # this still cleans up the gate we actually hold.
  _fleet_gate_drop "$gate" "$fence"
  return 1
}
_fleet_gate_sole() { # _fleet_gate_sole <gate> <fence> -> 0 iff <fence> is the gate's only fence
  local f
  for f in "$1"/fence.*; do
    [ "$f" = "$2" ] || return 1
  done
  [ -d "$2" ]
}
# Drop only a gate this process still holds (its fence is still in it): a gate
# aged out from under a very slow holder now belongs to someone else.
_fleet_gate_drop() { # _fleet_gate_drop <gate> <fence>
  [ -n "$2" ] && [ -d "$2" ] && rm -rf "$1" 2>/dev/null
  return 0
}
# _fleet_release_admit <admit-dir>: the ONE way this script gives up its own
# admission lock. Gated, so it cannot land between a reclaimer's
# verification and its rename; pid-verified and removed by a fenced rename
# (not a bare rm), so a caller whose lock was
# legitimately reclaimed (a holder only PRESUMED dead) never deletes its
# successor's live one. Waits a bounded few dozen retries for the gate; if it
# cannot get it, the lock is left to age out (a REFUSED launch — SKIPPED-FLEET —
# for up to FLEET_ADMIT_STALE_SECS) and that is logged, never silent.
_fleet_release_admit() {
  local admit="$1" gate="$1.reclaim" iters=0 fence held_at
  while ! _fleet_gate_take "$gate"; do
    iters=$((iters + 1))
    # The retry window (ITERS x RETRY_SLEEP = 160 x 0.05 = 8s) must exceed
    # FLEET_ADMIT_GATE_STALE_SECS (5s): an orphaned gate younger than that is
    # only breakable once it ages, so a shorter window gives up on a gate that
    # would have become breakable. test-bank-preflight-admit-gate.sh (j) asserts
    # the relation over these defaults.
    if [ "$iters" -ge "${FLEET_ADMIT_RELEASE_ITERS:-160}" ]; then
      echo "bank-preflight: could not take the admit-lock gate ($gate) to release $admit after $iters tries — leaving it to age out (launches are refused for up to ${FLEET_ADMIT_STALE_SECS:-60}s)" >&2
      return 1
    fi
    _fleet_admit_hook release-retry "$gate"
    sleep "${FLEET_ADMIT_RETRY_SLEEP:-0.05}"
  done
  fence="$_fleet_gate_fence"
  # Fenced like a steal: a live holder is reclaimed once it passes the hold
  # ceiling, so a releaser paused after its pid check could otherwise delete
  # the reclaimer's lock. The rename targets a path through our fence and
  # fails once the gate is not ours; the victim goes when the gate drops.
  if [ -n "$fence" ] && [ "$(cat "$admit/pid" 2>/dev/null)" = "$$" ]; then
    held_at="$(cat "$admit/acquired" 2>/dev/null)" || held_at=""
    if mv "$admit" "$fence/victim" 2>/dev/null && [ "${LAUNCH_INTENT:-}" = 1 ]; then
      case "$held_at" in
        ''|*[!0-9]*|???????????*) ;;
        *) echo "bank-preflight: admission lock held $(( $(date +%s) - 10#$held_at ))s" >&2 ;;
      esac
    fi
  fi
  _fleet_gate_drop "$gate" "$fence"
  return 0
}
_fleet_pidns_read() {
  [ -z "${_fleet_pidns_read_done:-}" ] || return 0
  _fleet_pidns_read_done=1
  _fleet_pidns_self="$(readlink /proc/self/ns/pid 2>/dev/null)" || _fleet_pidns_self=""
  if [ -z "$_fleet_pidns_self" ] && [ "$(uname -s 2>/dev/null)" != Linux ]; then _fleet_pidns_self=none; fi
}
_fleet_pidns_write() {
  _fleet_pidns_read
  [ -z "${_fleet_pidns_self:-}" ] || printf '%s\n' "$_fleet_pidns_self" > "$1/pidns" 2>/dev/null || :
}
_fleet_pid_confirmed_dead() {
  local rc=0
  declare -F proc_tree_process_alive >/dev/null 2>&1 || return 1
  _fleet_pidns_read
  [ -n "${_fleet_pidns_self:-}" ] && [ "$(cat "$1/pidns" 2>/dev/null)" = "$_fleet_pidns_self" ] || return 1
  proc_tree_process_alive "$2" || rc=$?
  [ "$rc" -eq 1 ]
}
_fleet_steal_stale_admit_gated() { # runs UNDER the gate — see _fleet_steal_stale_admit below
  local admit="$1" expected_at="$2" fence="$3" victim stolen_at
  # The verification the rename below cannot do for itself: is what occupies
  # "$admit" NOW still the stale entry the caller observed? Nothing can change
  # that between here and the rename (fresh claims need an absent admit,
  # steals/releases need the gate we hold), so a mismatch is a clean refusal —
  # no rename, no restore, no empty window.
  stolen_at="$(cat "$admit/acquired" 2>/dev/null)" || stolen_at=""
  [ "$stolen_at" = "$expected_at" ] || return 1
  if [ -n "${4:-}" ]; then
    [ "$(cat "$admit/pid" 2>/dev/null)" = "$4" ] && _fleet_pid_confirmed_dead "$admit" "$4" || return 1
  fi
  _fleet_admit_hook post-verify "$admit"
  # Fenced: the victim lives INSIDE our gate, so this rename fails
  # outright if the gate was broken while we were paused anywhere since taking
  # it — and a successful one proves we held it the whole time, i.e. "$admit" is
  # still exactly what we verified above. The victim goes when the gate drops.
  [ -n "$fence" ] || return 1
  victim="$fence/victim"
  mv "$admit" "$victim" 2>/dev/null || return 1
  _fleet_admit_hook post-rename "$admit"
  stolen_at="$(cat "$victim/acquired" 2>/dev/null)" || stolen_at=""
  if [ "$stolen_at" != "$expected_at" ]; then
    # Defence in depth, unreachable while every displacer holds the gate:
    # arm-resume.sh resolves the preflight relative to ITSELF, so an arm
    # launched from a worktree runs an OLDER, ungated copy against the same
    # slot dir, and such an actor can still swap a fresh claim in after our
    # check above. If our rename displaced one, put it back rather than
    # clobber it — but only if the slot is still empty. codex-1 (this round):
    # if a THIRD party has since claimed "$admit" (because our own mv vacated
    # it for the instant between here and the check), `mv victim admit` onto an
    # existing directory nests the displaced fresh claim inside it (POSIX
    # mv-into-directory semantics) instead of restoring it — corrupting both.
    # The displaced victim stays inside our fence and goes with the gate when
    # it drops; `.admit.stale.*` victims left by older copies are
    # swept by the debris pass in the prune below.
    # A plain `[ -e ] || mv` here is
    # itself a check-then-act race — a FOURTH party's `mkdir "$admit"` can
    # land in the instant between the `[ -e ]` test and the `mv`, and `mv`
    # onto an existing directory would then silently NEST the fourth party's
    # fresh claim inside the restored victim (POSIX mv-into-directory
    # semantics) rather than fail, corrupting both. `mkdir` itself is the
    # only atomic "claim iff absent" primitive available here, so restore by
    # attempting to atomically CLAIM `$admit` fresh, and only copy the
    # displaced claim's own metadata IN once that succeeds — a plain `mkdir`
    # can never nest or clobber; it either wins the empty slot outright or
    # fails closed, leaving the fourth party's claim exactly as it was.
    # Reproducing the displaced claim's exact original stamp is best-effort
    # only (advisory, like the `pid` write in _fleet_claim_admit below): the
    # atomic mkdir above is what protects exclusion, not the stamp contents —
    # a failed copy here just makes the restored claim look freshly taken,
    # which is safe (it only delays, never breaks, a future staleness check).
    if mkdir "$admit" 2>/dev/null; then
      cp -p "$victim/acquired" "$admit/acquired" 2>/dev/null
      cp -p "$victim/pid" "$admit/pid" 2>/dev/null
    fi
    return 1
  fi
  rm -rf "$victim" 2>/dev/null
  if mkdir "$admit" 2>/dev/null; then
    # same bug class as the fix in _fleet_claim_admit below — an unchecked stamp write here can
    # fail (disk full, permissions) and still `return 0`, handing the caller
    # an unstamped claim that can never age out. Fail the reclaim and give
    # up the empty dir instead of proceeding on an unprotected slot.
    if _fleet_admit_stamp_or_fail "$admit"; then
      # this steal DID claim
      # ownership, so record OUR OWN pid here too — same as the fresh-claim
      # path in _fleet_claim_admit below — so a subsequent staleness check
      # against a holder that is still genuinely inside the critical section
      # can find a live pid to protect. codex-5 (same round): `rm -rf`, not
      # `rmdir`, on the fallback below — redirection into "$admit/acquired"
      # creates that file before `date` runs, so a `date` failure can leave
      # a non-empty (if zero-byte) directory that a bare `rmdir` cannot remove,
      # wedging this reclaim attempt's own cleanup. The pid write
      # fails CLOSED too — every release is now pid-verified, so a pid-less
      # claim could never be released by its owner and would wedge admission
      # until it aged out.
      if printf '%s\n' "$$" > "$admit/pid" 2>/dev/null; then
        _fleet_pidns_write "$admit"
        return 0
      fi
    fi
    rm -rf "$admit" 2>/dev/null
  fi
  return 1
}
_fleet_steal_stale_admit() {
  local gate="$1.reclaim" rc fence
  _fleet_gate_take "$gate" || return 1
  fence="$_fleet_gate_fence"
  _fleet_steal_stale_admit_gated "$1" "$2" "$fence" "${3:-}"
  rc=$?
  _fleet_gate_drop "$gate" "$fence"
  return "$rc"
}
_fleet_claim_admit() { # _fleet_claim_admit <admit-dir>
  local admit="$1" held_at age
  if mkdir "$admit" 2>/dev/null; then
    if _fleet_admit_stamp_or_fail "$admit"; then
      # a fresh claim never wrote a
      # `pid` file, so the live-owner check below (kill -0 on $admit/pid)
      # always read empty/missing and could never protect an actively held
      # lock — a census lasting beyond FLEET_ADMIT_STALE_SECS let a
      # concurrent caller reclaim it and admit alongside the real holder.
      # $$ is this preflight subshell's own pid: the critical section is
      # this subshell's body, so that is the pid whose liveness actually
      # answers "is the holder still in here" (a slow filesystem, a GC
      # pause) -- not the launcher's pid, which is what the RESERVATION's
      # own pid file (below) tracks for a different purpose (whether the
      # launcher that created it is still around to own a release).
      # Fails CLOSED like the stamp below — releases are
      # pid-verified now, so a claim whose pid write failed could never be
      # released by its owner and would wedge admission until it aged out.
      if printf '%s\n' "$$" > "$admit/pid" 2>/dev/null; then
        _fleet_pidns_write "$admit"
        return 0
      fi
    fi
    # codex-2 (this round): the stamp (or pid) write itself failed (disk full,
    # permissions) — don't return success over an unstamped claim nobody can
    # ever age out. codex-5 (4th panel round): NOT still empty — `>` opens
    # and creates "$admit/acquired" before `date` runs, so a `date` failure
    # leaves that zero-byte file behind; `rmdir` refuses a non-empty
    # directory, so `rm -rf` is required to actually remove the failed claim.
    rm -rf "$admit" 2>/dev/null
    return 1
  fi
  held_at="$(cat "$admit/acquired" 2>/dev/null)" || held_at=""
  case "$held_at" in
    # No readable stamp yet: a fresh claim racing the stamp write, or a crash
    # between mkdir and the stamp write. codex-2 (this round): the crash case
    # used to `return 1` forever with no time reference to ever age out —
    # wedging admission permanently for anyone who has to fall through this
    # branch. Stamp it now instead: idempotent against a genuine concurrent
    # owner (who has already written, or is about to, the same "now"), and it
    # turns an unreclaimable orphan into one reclaimable
    # FLEET_ADMIT_STALE_SECS from THIS observation.
    ''|*[!0-9]*) _fleet_admit_stamp_or_fail "$admit"; return 1 ;;
  esac
  age=$(( $(date +%s) - held_at ))
  _fleet_held_pid="$(cat "$admit/pid" 2>/dev/null)"
  case "$_fleet_held_pid" in
    ''|*[!0-9]*) ;;
    *) if _fleet_pid_confirmed_dead "$admit" "$_fleet_held_pid"; then
         echo "bank-preflight: reclaiming the fleet admission lock ($admit) from a dead holder pid $_fleet_held_pid (age ${age}s)" >&2
         _fleet_steal_stale_admit "$admit" "$held_at" "$_fleet_held_pid"
         return
       fi ;;
  esac
  [ "$age" -ge "${FLEET_ADMIT_STALE_SECS:-60}" ] || return 1
  # Age alone cannot tell a
  # crashed holder from one still legitimately inside the critical section
  # (a slow filesystem, a GC pause) — reclaiming out from under a still-live
  # holder loses mutual exclusion outright, and restoring its metadata on a
  # lost race above cannot undo that. The recorded pid is always same-host
  # (this slot dir is per-user tmpfs), so a live pid we own is authoritative:
  # refuse to reclaim while it is still running, no matter how stale the
  # timestamp looks. An unreadable/corrupt pid (crash before the pid write)
  # cannot be verified either way, so it falls through to the existing
  # age-only reclaim rather than wedging forever on an unverifiable holder.
  _fleet_held_pid="$(cat "$admit/pid" 2>/dev/null)"
  case "$_fleet_held_pid" in
    ''|*[!0-9]*) : ;;
    *) if kill -0 "$_fleet_held_pid" 2>/dev/null; then
         # A live holder is trusted only up to a hard ceiling: a preflight
         # blocked inside the lock (hung network, stopped process) would
         # otherwise refuse every launch on the host forever.
         _fleet_max_hold="${FLEET_ADMIT_MAX_HOLD_SECS:-$(( 10#${FLEET_ADMIT_STALE_SECS:-60} * 10 ))}"
         [ "$age" -ge "$_fleet_max_hold" ] || return 1
         echo "bank-preflight: reclaiming the fleet admission lock ($admit) from a live but blocked holder pid $_fleet_held_pid (age ${age}s, past the ${_fleet_max_hold}s ceiling)" >&2
       fi ;;
  esac
  _fleet_steal_stale_admit "$admit" "$held_at"
}

fleet_n=0
fleet_native=0
fleet_claudex=0
fleet_openrouter=0
_fleet_live_names=""
_fleet_procfs_warned=0

# _fleet_cmdline_name <pid>: sets _fleet_argv_name to the exact argv
# element after the first `-n` in <pid>'s NUL-separated /proc cmdline. Returns 0
# with the name set, 1 when cmdline is unreadable (no procfs, another platform, a
# stub — the caller falls back to the ps line), 2 when it is readable but has no
# `-n` (or the file vanished mid-read): no name, so nothing is consumed. A global,
# not a `$(...)`, on purpose: command substitution strips trailing newlines, which
# would turn the name "NAME<LF>" into a plain "NAME".
_fleet_cmdline_name() {
  local _fcn_file="${FLEET_PROC:-/proc}/$1/cmdline" _fcn_arg _fcn_want=0
  _fleet_argv_name=""
  [ -r "$_fcn_file" ] || return 1
  while IFS= read -r -d '' _fcn_arg || [ -n "$_fcn_arg" ]; do
    if [ "$_fcn_want" -eq 1 ]; then _fleet_argv_name="$_fcn_arg"; return 0; fi
    [ "$_fcn_arg" = -n ] && _fcn_want=1
    # read-sink-ok: a procfs cmdline path built from a pid; FLEET_PROC is the /proc test seam
  done 2>/dev/null <"$_fcn_file"
  return 2
}

# _fleet_census: captures the process
# table fresh and (re)sets fleet_n/fleet_native/fleet_claudex/_fleet_live_names
# from it. Factored into a function so it can be called a SECOND time, while
# holding the admission lock below, instead of once up front — a snapshot
# taken before the lock is stale by the time the cap decision runs inside the
# critical section (a session can start or exit in that gap under real
# contention), so the pre-lock call below is only a fail-fast sanity check;
# the decision that actually gates admission uses the in-lock re-census.
# Sets _fleet_ps_cmd/_fleet_ps_rc as a side effect so callers can report a
# failed census; returns 1 without touching the counters on failure so a
# caller can fall back to the last-known-good snapshot instead of zeroing it.
_fleet_census() {
  local _fc_n=0 _fc_native=0 _fc_claudex=0 _fc_openrouter=0 _fc_names="" _fc_raw
  # Plain (non-IFS=) `read` here is deliberate: a real `ps -eo pid=,args=`
  # right-justifies the PID column with LEADING spaces for every row
  # narrower than the widest pid in the table, and default `read` field
  # splitting trims that leading whitespace before assigning $_fleet_pid —
  # an explicit `IFS= read -r` whole-line capture followed by `${line%% *}`
  # does NOT, and silently produces an EMPTY pid (failing is_int, and so
  # silently dropping the row) for every line except the one with the
  # widest pid in the table.
  if [ -n "${FLEET_PS_CMD:-}" ]; then
    _fleet_ps_cmd="$FLEET_PS_CMD"
    _fc_raw="$("$FLEET_PS_CMD" 2>&1)"
  else
    # -ww: with COLUMNS in the environment (a chief's Stop hook inherits it)
    # a bare ps cuts every argv to that width and the `-n NAME` is lost.
    _fleet_ps_cmd="ps -ww -eo pid=,args="
    _fc_raw="$(ps -ww -eo pid=,args= 2>&1)" || { _fleet_ps_cmd="ps -eo pid=,args="; _fc_raw="$(ps -eo pid=,args= 2>&1)"; }
  fi
  _fleet_ps_rc=$?
  [ "$_fleet_ps_rc" -eq 0 ] || return 1
  while read -r _fleet_pid _fleet_rest; do
    is_int "$_fleet_pid" || continue
    _fleet_comm="$(cat "${FLEET_PROC:-/proc}/$_fleet_pid/comm" 2>/dev/null)"
    if [ -n "$_fleet_comm" ]; then
      [ "$_fleet_comm" = claude ] || continue
    elif [ "$_fleet_procfs_warned" -eq 0 ]; then
      echo "bank-preflight: comm unreadable for at least one fleet candidate (pid $_fleet_pid) — falling back to argv-only matching for it (less precise: may double-count a launcher/child pair)" >&2
      _fleet_procfs_warned=1
    fi
    # a live session with this name CONSUMES its reservation
    # (below) — same match shape as the FLEET_CANDIDATES filter itself, so a
    # session counted here is recognized consistently there.
    # The name is the EXACT argv element after `-n` where procfs
    # gives it (a name with spaces stays whole, so it can be tied to one live
    # session by identity); only when cmdline is unreadable does it fall back to
    # the FIRST whitespace token of the ps line. A name with a control character
    # can be neither one list line nor a reservation name (refused at reserve
    # time), so it is left out — over-count, never a forged or stripped entry.
    _fleet_name=""
    _fleet_cmdline_name "$_fleet_pid"
    case $? in
      0) _fleet_name="$_fleet_argv_name" ;;
      1) _fleet_name="$(printf '%s\n' "$_fleet_rest" | grep -oE -- '-n[[:space:]]+(HIMMEL|LUNA)-[^[:space:]]*' | head -1 | awk '{print $2}')" ;;
    esac
    case "$_fleet_name" in *[[:cntrl:]]*) _fleet_name="" ;; esac
    [ -n "$_fleet_name" ] && _fc_names="$_fc_names
$_fleet_name"
    # a worker that has WRAPPED (queue lock released, last status
    # bullet WRAPPED) no longer needs the slot even while its process/window
    # is still alive — exclude it from the counts that gate FLEET_CAP. Its
    # name still went into _fc_names above so a pending reservation under
    # that name is still recognized as consumed. _fleet_wrapped_sourced is a
    # once-per-census memo: sourcing failure means every process counts
    # (fail toward the cap), same as any other lookup failure below.
    if [ -z "${_fleet_wrapped_sourced:-}" ]; then
      _fleet_wrapped_sourced=1
      # shellcheck source=scripts/lib/fleet-wrapped.sh
      . "$(dirname "${BASH_SOURCE[0]}")/fleet-wrapped.sh" 2>/dev/null && _fleet_wrapped_ok=1 || _fleet_wrapped_ok=0
    fi
    if [ -z "${_managed_target:-}" ] && [ "${_fleet_wrapped_ok:-0}" -eq 1 ] && [ -n "$_fleet_name" ] \
      && fleet_process_is_wrapped_and_free "$_fleet_pid" "$_fleet_name"; then
      continue
    fi
    _fc_n=$((_fc_n + 1))
    case "$(_fleet_lane_of "$_fleet_pid")" in
      claudex) _fc_claudex=$((_fc_claudex + 1)) ;;
      openrouter) _fc_openrouter=$((_fc_openrouter + 1)) ;;
      *) _fc_native=$((_fc_native + 1)) ;;
    esac
  done <<FLEET_CANDIDATES
$(printf '%s\n' "$_fc_raw" \
  | grep -E -- '-n[[:space:]]+(HIMMEL|LUNA)-' \
  | grep -vE -- '-n[[:space:]]+(HIMMEL|LUNA)-[^[:space:]]*-(console|chief)([[:space:]]|$)')
FLEET_CANDIDATES
  fleet_n=$_fc_n
  fleet_native=$_fc_native
  fleet_claudex=$_fc_claudex
  fleet_openrouter=$_fc_openrouter
  _fleet_live_names=$_fc_names
  return 0
}

# early reclaim only for a confirmed dead owner with no live
# named session. Admission already serializes reservations; use its fenced
# reclaim gate as well, rechecking identity and liveness before the rename.
_fleet_reclaim_dead_reservation() {
  local dir="$1" owner="$2" expires="$3" name="$4" sname="$5" gate="$SLOTS/.admit.reclaim" fence rc=1 now grace seen
  case "$owner" in ''|0|*[!0-9]*) return 1 ;; esac
  kill -0 "$owner" 2>/dev/null && return 1
  _fleet_gate_take "$gate" || return 1
  fence="$_fleet_gate_fence"
  _fleet_admit_hook reservation-pre-verify "$dir"
  if _fleet_census &&
     [ "$(cat "$SLOTS/.admit/pid" 2>/dev/null)" = "$$" ] &&
     [ "$(cat "${dir}pid" 2>/dev/null)" = "$owner" ] &&
     [ "$(cat "${dir}expires" 2>/dev/null)" = "$expires" ] &&
     [ "$(cat "${dir}name" 2>/dev/null)" = "$sname" ] &&
     ! kill -0 "$owner" 2>/dev/null; then
    # a dead owner is not proof the launch failed — headed-arm.sh
    # exits 7 when the session is not visible after ~5 s, yet it can come up
    # later. Hold the slot for FLEET_RECLAIM_GRACE_SECS (default 60) from the
    # first pass that saw the owner dead. A missing or corrupt stamp restarts
    # the window, so every failure delays the reclaim, never hastens it.
    now=$(date +%s)
    grace="${FLEET_RECLAIM_GRACE_SECS:-60}"
    # Bounded digits, read base 10: a leading zero ("08") is not octal here.
    case "$grace" in ''|*[!0-9]*|??????????*) grace=60 ;; esac
    seen="$(cat "${dir}dead_seen" 2>/dev/null)" || seen=""
    case "$seen" in
      ''|*[!0-9]*|????????????*) printf '%s\n' "$now" > "${dir}dead_seen" 2>/dev/null; seen=$now ;;
    esac
    if [ $((now - 10#$seen)) -ge $((10#$grace)) ] &&
       ! { [ -n "$name" ] && printf '%s\n' "$_fleet_live_names" | grep -xF "$name" >/dev/null; } &&
       ! { [ -n "$sname" ] && printf '%s\n' "$_fleet_live_names" | grep -xF "$sname" >/dev/null; }; then
      # Rename through our fence: a paused holder cannot act after gate break.
      if mv "${dir%/}" "$fence/reservation" 2>/dev/null; then
        rm -rf "$fence/reservation" 2>/dev/null
        rc=0
      fi
    fi
  fi
  _fleet_gate_drop "$gate" "$fence"
  return "$rc"
}

_fleet_holder_line() {
  local pid at
  pid="$(cat "$SLOTS/.admit/pid" 2>/dev/null)"
  at="$(cat "$SLOTS/.admit/acquired" 2>/dev/null)"
  case "$pid" in ''|*[!0-9]*) at="" ;; esac
  case "$at" in
    ''|*[!0-9]*) ;;
    *) echo "bank-preflight: admission lock held by holder pid $pid (age $(( $(date +%s) - 10#$at ))s, command: $(ps -o comm= -p "$pid" 2>/dev/null | head -c 64))" >&2 ;;
  esac
}

_fleet_readmit() {
  local point="$1" n="${_FLEET_READMIT_N:-0}" t0="$_FLEET_ADMIT_T0" name word
  case "$n" in 0|1) ;; *) n=2 ;; esac
  if [ "$LAUNCH_INTENT" = 1 ] && [ "$n" -lt 2 ] &&
     [ $(( $(date +%s) - _FLEET_ADMIT_T0 )) -lt "$_FLEET_BUDGET" ] && [ -x "$BASH" ]; then
    echo "bank-preflight: admission lock lost ($point) — re-running admission ($((n + 1)) of 2)" >&2
    _fleet_holder_line
    for name in $(compgen -e); do
      # shellcheck disable=SC2163
      case "$_FLEET_ENTRY_NAMES" in *" $name "*) ;; *) export -n "$name"; unset "$name" ;; esac
    done
    for word in ${_FLEET_ENTRY_ENV[@]+"${_FLEET_ENTRY_ENV[@]}"}; do
      # shellcheck disable=SC2163
      export "$word"
    done
    export _FLEET_READMIT_N=$((n + 1)) _FLEET_ADMIT_T0="$t0"
    shopt -s execfail
    exec "$BASH" "$0" ${_FLEET_ENTRY_ARGS[@]+"${_FLEET_ENTRY_ARGS[@]}"}
  fi
  echo "bank-preflight: the fleet admission lock ($SLOTS/.admit) was lost during admission ($point) and the re-admissions did not keep it — refusing" >&2
  _fleet_holder_line
  emit SKIPPED-FLEET
}

if ! _fleet_census; then
  echo "bank-preflight: fleet process census failed ('$_fleet_ps_cmd' exited $_fleet_ps_rc) — cannot verify the fleet is under cap; refusing rather than silently permitting an unbounded launch" >&2
  echo "bank-preflight: FLEET ?/$FLEET_CAP" >&2
  # codex-2 (CR review, 4th panel round, Suggestion): the documented
  # FLEET_CAP_OK=1 override must apply here too - a broken/unsupported
  # census is exactly the situation where the operator most needs the
  # bypass to recover a launch, and it must not be reachable only on the
  # ordinary at/over-cap path below.
  if [ "${FLEET_CAP_OK:-}" = "1" ]; then
    echo "bank-preflight: FLEET_CAP_OK bypass in effect (launching shell only) — proceeding despite the failed census" >&2
  elif [ "$LAUNCH_INTENT" = "1" ]; then
    emit SKIPPED-FLEET
  else
    echo "bank-preflight: not a declared launch (CADENCE_USAGE_LAUNCH unset) — reporting only, not refusing" >&2
  fi
fi

# slot dir is per-user tmpfs, never inside the repo or the
# handover root — reservations must not survive a reboot or leak into
# anything git-tracked.
SLOTS="${HIMMEL_FLEET_SLOTS:-${XDG_RUNTIME_DIR:-/tmp}/himmel-fleet-$(id -u)}"
if [ -n "${_managed_target:-}" ]; then
  if ! SLOTS=$(printf '%s\n' "$_managed_scope" | jq -er .slots) && [ "$LAUNCH_INTENT" = 1 ]; then emit SKIPPED-FLEET; fi
fi
mkdir -p "$SLOTS" 2>/dev/null

fleet_reserved=0
# api-lane reservations (lane file = api) are counted apart from
# the subscription FLEET and held to their own cap.
fleet_api_reserved=0
fleet_legacy_api_reserved=0
API_CAP="${HIMMEL_API_MAX_CONCURRENT:-10}"
is_int "$API_CAP" || API_CAP=10
_fleet_admitted=0
_fleet_admit_iters=0
# shellcheck source=scripts/lib/proc-tree.sh
. "$(dirname "$0")/proc-tree.sh" 2>/dev/null || :  # swallow-ok: a tree without proc-tree.sh (an adopter copy) keeps the stale-age path
_fleet_admit_floor="${FLEET_ADMIT_RETRY_ITERS:-100}"
case "$_fleet_admit_floor" in ''|*[!0-9]*|??????????*) _fleet_admit_floor=100 ;; esac
_fleet_admit_floor=$((10#$_fleet_admit_floor))
if [ "$LAUNCH_INTENT" = 1 ] && [ -n "${_FLEET_READMIT_N:-}" ]; then _fleet_admit_floor=1; fi
while :; do
  _fleet_claim_admit "$SLOTS/.admit" && { _fleet_admitted=1; break; }
  if [ "$_fleet_admit_iters" -lt $((_fleet_admit_floor - 1)) ]; then
    sleep "${FLEET_ADMIT_RETRY_SLEEP:-0.05}"
    _fleet_admit_iters=$((_fleet_admit_iters + 1))
    continue
  fi
  _fleet_admit_iters=$((_fleet_admit_iters + 1))
  [ "$LAUNCH_INTENT" = 1 ] && [ $(( $(date +%s) - _FLEET_ADMIT_T0 )) -lt "$_FLEET_BUDGET" ] || break
  sleep 0.25
done

if [ "$_fleet_admitted" -eq 1 ]; then
  # re-census now, while holding
  # the admission lock, so the count feeding the cap decision below cannot
  # go stale between the pre-lock snapshot above and here — a session can
  # start or exit in that gap under real contention. A transient failure of this second census used to fall
  # back to the pre-lock snapshot silently (_fleet_census leaves the counters
  # untouched on failure) and admit on it — the same "cannot verify the
  # fleet is under cap" situation as the pre-lock census failure above, just
  # reached from inside the lock instead of before it, so it gets the same
  # refuse-unless-bypassed treatment rather than a silent pass-through.
  if ! _fleet_census; then
    echo "bank-preflight: in-lock fleet census failed ('$_fleet_ps_cmd' exited $_fleet_ps_rc) — cannot verify the fleet is under cap; refusing rather than admit on a stale pre-lock snapshot" >&2
    # once the release SUCCEEDS the flag
    # must drop — on the bypass/informational branches below (the
    # LAUNCH_INTENT=1 refusal branch `emit`s and exits, so it never reaches
    # this), execution falls through to the final
    # `[ "$_fleet_admitted" -eq 1 ] && _fleet_release_admit` cleanup, which would
    # then delete whatever a DIFFERENT caller has legitimately claimed in the
    # meantime. The gated release can now FAIL (gate
    # busy past its retries, lock left to age out), so the flag drops only on
    # success. A failed release keeps it set: the prune pass stays gated on
    # still holding the lock and the final cleanup retries — safe, since every
    # release is pid-verified and cannot remove a successor's lock.
    if _fleet_release_admit "$SLOTS/.admit"; then _fleet_admitted=0; fi
    if [ "${FLEET_CAP_OK:-}" = "1" ]; then
      echo "bank-preflight: FLEET_CAP_OK bypass in effect (launching shell only) — proceeding despite the failed in-lock census" >&2
    elif [ "$LAUNCH_INTENT" = "1" ]; then
      emit SKIPPED-FLEET
    else
      echo "bank-preflight: not a declared launch (CADENCE_USAGE_LAUNCH unset) — reporting only, not refusing" >&2
    fi
  fi
  # this whole prune pass must stay
  # gated on STILL holding the lock — the in-lock-census-failure branch above
  # can reset _fleet_admitted to 0 and `rm -rf` .admit early (the bypass and
  # informational sub-branches there don't exit), and this `if` only tested
  # the ORIGINAL claim result once, at the top: without re-checking here, the
  # loop below ran UNLOCKED. An unlocked prune reading another caller's
  # `expires` file in the gap between ITS `mkdir` and its `expires` write
  # (both above, in `_fleet_reserve`) sees the case-statement's
  # unreadable/corrupt branch and deletes that brand-new reservation before
  # its owner ever finishes creating it.
  if [ "$_fleet_admitted" -eq 1 ]; then
    _fleet_now=$(date +%s)
    # displaced-victim debris — `.admit.stale.*` (steal victims of
    # older, unfenced copies of this script) and `.admit.reclaim.broken.*`
    # (gate-break victims whose breaker died before its rm and that no gate
    # holder has swept since) — is dot-prefixed
    # so the reservation glob below never counts it, which also means that
    # glob never prunes it. Its own pass, aged from FIRST SIGHTING: a pass
    # stamps `seen` into an unstamped victim and removes it once that is
    # FLEET_ADMIT_DEBRIS_SECS old, so a victim still in flight (read by its
    # renamer within milliseconds) is never removed on the pass that first
    # meets it. Removing one early anyway is only ever a refusal, never an
    # over-admit: its renamer reads an empty stamp, takes the mismatch branch
    # and returns 1, leaving at most an unstamped lock that ages out.
    for _fleet_debris in "$SLOTS"/.admit.stale.* "$SLOTS"/.admit.reclaim.broken.*; do
      [ -d "$_fleet_debris" ] || continue
      _fleet_debris_seen="$(cat "$_fleet_debris/seen" 2>/dev/null)" || _fleet_debris_seen=""
      # bounded digits, read base 10 — a leading zero ("08") is not
      # octal, and an overlong string is a corrupt stamp (re-stamped, kept).
      case "$_fleet_debris_seen" in
        ''|*[!0-9]*|????????????*) printf '%s\n' "$_fleet_now" > "$_fleet_debris/seen" 2>/dev/null; continue ;;
      esac
      [ $((_fleet_now - 10#$_fleet_debris_seen)) -ge "${FLEET_ADMIT_DEBRIS_SECS:-600}" ] && rm -rf "$_fleet_debris" 2>/dev/null
    done
    for _fleet_resv in "$SLOTS"/*/; do
      [ -d "$_fleet_resv" ] || continue
      # Parameter expansion, not `$(basename)`: command substitution strips a
      # trailing newline from the directory name.
      _fleet_resv_name="${_fleet_resv%/}"
      _fleet_resv_name="${_fleet_resv_name##*/}"
      [ "$_fleet_resv_name" = .admit ] && continue
      if [ -e "${_fleet_resv}managed.json" ]; then
        # Current typed ownership has no TTL. A lost launcher is unknown;
        # only its exact definite terminal receipt releases the reservation.
        _managed_name=$(cat "${_fleet_resv}name" 2>/dev/null) || _managed_name=''
        if [ -n "$_managed_name" ] && printf '%s\n' "$_fleet_live_names" | grep -qxF "$_managed_name"; then continue; fi
        fleet_reserved=$((fleet_reserved + 1))
        if [ "$(cat "${_fleet_resv}lane" 2>/dev/null)" = api ]; then fleet_api_reserved=$((fleet_api_reserved + 1)); fi
        continue
      fi
      _fleet_resv_expires="$(cat "${_fleet_resv}expires" 2>/dev/null)"
      case "$_fleet_resv_expires" in
        # Unreadable/corrupt metadata is not a valid reservation — prune it
        # the same as an expired one rather than counting it forever.
        ''|*[!0-9]*) rm -rf "$_fleet_resv" 2>/dev/null; continue ;;
      esac
      if [ "$_fleet_now" -ge "$_fleet_resv_expires" ]; then
        rm -rf "$_fleet_resv" 2>/dev/null
        continue
      fi
      # A live session with this name already counted in fleet_n above
      # CONSUMES the reservation — do not double-count the same slot.
      # Consuming must DELETE the reservation, not just
      # skip it in the count — left on disk, it keeps refusing a same-name
      # relaunch as a duplicate (line ~356) for up to the full TTL after the
      # session that consumed it has already exited, with no live session left
      # to justify the refusal.
      #
      # matched on the directory name (every reservation, incl.
      # ones written by an older copy of this script that has no `name` file)
      # OR the raw worker name in `name`, so a name hashed into its directory key
      # ('/', a leading '.', over NAME_MAX) is consumed instead of
      # double-counted until its TTL.
      # INVARIANT: the census may OVER-count (a launch is refused for at most
      # the TTL — safe) but must never UNDER-count (admits past the cap).
      # A live name is the FULL `-n` argv element (read from
      # /proc/<pid>/cmdline), so consumption is identity on the whole name — a
      # name with whitespace is consumed only by the session with that exact
      # name, and a live `-n "NAME anything"` no longer consumes a NAME
      # reservation. A name with a control character is never a
      # census entry (and never a reservation, see `_fleet_reserve`'s caller),
      # so it cannot forge a match.
      _fleet_resv_sname=""
      # The whole file, not its first line: a name file with a second line
      # (a forged or hand-edited one; `_fleet_reserve` writes one
      # line) has no single identity, so it matches nothing. `read -d ''` keeps
      # every trailing newline (`$(cat)` would strip them all, turning
      # "name<LF><LF>" back into "name"); only the writer's one LF is dropped.
      # `read -d ''` also stops at a NUL, which the writer cannot emit: a status
      # of 0 means one was found, so the prefix is not a complete identity.
      if [ -f "${_fleet_resv}name" ] &&
         IFS= read -r -d '' _fleet_resv_sname <"${_fleet_resv}name" 2>/dev/null; then
        _fleet_resv_sname=""
      fi
      _fleet_resv_sname="${_fleet_resv_sname%$'\n'}"
      case "$_fleet_resv_sname" in *[[:cntrl:]]*) _fleet_resv_sname="" ;; esac
      # The directory name is an identity of the same kind: `$(basename)`
      # strips a trailing newline, and a multi-line pattern given to `grep -F`
      # is a LIST, so a control-character name matches nothing.
      case "$_fleet_resv_name" in *[[:cntrl:]]*) _fleet_resv_name="" ;; esac
      if { [ -n "$_fleet_resv_name" ] &&
           printf '%s\n' "$_fleet_live_names" | grep -qxF "$_fleet_resv_name"; } ||
         { [ -n "$_fleet_resv_sname" ] &&
           printf '%s\n' "$_fleet_live_names" | grep -qxF "$_fleet_resv_sname"; }; then
        rm -rf "$_fleet_resv" 2>/dev/null
        continue
      fi
      _fleet_resv_owner="$(cat "${_fleet_resv}pid" 2>/dev/null)" || _fleet_resv_owner=""
      if _fleet_reclaim_dead_reservation "$_fleet_resv" "$_fleet_resv_owner" "$_fleet_resv_expires" "$_fleet_resv_name" "$_fleet_resv_sname"; then
        continue
      fi
      _fleet_resv_lane="$(cat "${_fleet_resv}lane" 2>/dev/null)" || _fleet_resv_lane=""
      case "$_fleet_resv_lane" in
        api) fleet_api_reserved=$((fleet_api_reserved + 1)); fleet_legacy_api_reserved=$((fleet_legacy_api_reserved + 1)) ;;
        *) fleet_reserved=$((fleet_reserved + 1)) ;;
      esac
    done
    fleet_n=$((fleet_n + fleet_reserved))
    if [ -n "${_managed_target:-}" ]; then fleet_n=$((fleet_n + fleet_legacy_api_reserved)); fi
  fi
fi

# A live holder blocked past the hold ceiling is reclaimed, so the census and
# prune above may have run on a lock that is no longer ours. Decide on it only
# while "$SLOTS/.admit/pid" still names this process; a lost lock is a refusal
# (the admission-failure branch below), never an admit on a stale census.
if [ "$_fleet_admitted" -eq 1 ] && [ "$(cat "$SLOTS/.admit/pid" 2>/dev/null)" != "$$" ]; then
  echo "bank-preflight: the fleet admission lock ($SLOTS/.admit) was reclaimed while this preflight held it — refusing to decide on a stale census" >&2
  _fleet_admitted=0
  _fleet_lock_lost=1
fi

echo "bank-preflight: FLEET native=$fleet_native claudex=$fleet_claudex openrouter=$fleet_openrouter reserved=$fleet_reserved total=$fleet_n/$FLEET_CAP" >&2
[ -z "${_fleet_cap_source:-}" ] || echo "$_fleet_cap_source" >&2
_fleet_own_recheck=false
if [ -n "${CADENCE_USAGE_RECHECK_ATTEMPT:-}" ]; then
  _fleet_own_recheck=$(python3 -I "$PREFLIGHT_LIB/fleet_runtime.py" reservation \
    --doc "${FLEET_LAUNCH_DOC:-}" --manifest "${FLEET_LAUNCH_MANIFEST:-}" \
    --attempt-id "$CADENCE_USAGE_RECHECK_ATTEMPT" --pid "${CADENCE_USAGE_CALLER_PID:-$$}") || _fleet_own_recheck=false
  if [ "$_fleet_own_recheck" = true ]; then
    fleet_n=$((fleet_n - 1))
    if [ "$LANE" = api ] && [ "$fleet_api_reserved" -gt 0 ]; then fleet_api_reserved=$((fleet_api_reserved - 1)); fi
  fi
fi

# api dispatch is OFF unless the reviewed one-shot launcher
# (scripts/api-lane/claude-api.sh) opts in with HIMMEL_API_LANE=on. The opt-in
# only reaches the credit-state verdict below; it never reads the native bank.
# Refuse before creating a fleet reservation for a launch that cannot happen.
if [ "$LANE" = api ] && [ "$LAUNCH_INTENT" = "1" ] && [ "${HIMMEL_API_LANE:-}" != "on" ]; then
  echo "bank-preflight: api dispatch is OFF (set by the reviewed api-lane launcher only) — worker=$WORKER refusing" >&2
  if [ "$_fleet_admitted" -eq 1 ]; then
    _fleet_release_admit "$SLOTS/.admit"
  fi
  emit SKIPPED-BANK
fi

if [ "$_fleet_admitted" -eq 0 ]; then
  if [ "${_fleet_lock_lost:-0}" = 1 ] && [ "${FLEET_CAP_OK:-}" != "1" ] && [ "$LAUNCH_INTENT" = "1" ]; then
    _fleet_readmit in-lock
  fi
  echo "bank-preflight: could not acquire the fleet admission lock ($SLOTS/.admit) after $_fleet_admit_iters retries — cannot verify the fleet is under cap" >&2
  _fleet_holder_line
  if [ "${FLEET_CAP_OK:-}" = "1" ]; then
    echo "bank-preflight: FLEET_CAP_OK bypass in effect (launching shell only) — proceeding despite the admission-lock failure" >&2
  elif [ "$LAUNCH_INTENT" = "1" ]; then
    emit SKIPPED-FLEET
  else
    echo "bank-preflight: not a declared launch (CADENCE_USAGE_LAUNCH unset) — reporting only, not refusing" >&2
  fi
elif [ "$LANE" = api ] && [ "$fleet_api_reserved" -ge "$API_CAP" ]; then
  if [ "${FLEET_CAP_OK:-}" = "1" ]; then
    echo "bank-preflight: api lane at/over its own cap ($fleet_api_reserved/$API_CAP) — FLEET_CAP_OK bypass in effect (launching shell only), proceeding" >&2
  elif [ "$LAUNCH_INTENT" = "1" ]; then
    echo "bank-preflight: api lane at/over its own cap ($fleet_api_reserved/$API_CAP) — skipping worker=$WORKER (HIMMEL_API_MAX_CONCURRENT)" >&2
    _fleet_release_admit "$SLOTS/.admit"
    emit SKIPPED-FLEET
  else
    echo "bank-preflight: api lane at/over its own cap ($fleet_api_reserved/$API_CAP) — not a declared launch (CADENCE_USAGE_LAUNCH unset), reporting only" >&2
  fi
elif { [ "$LANE" != api ] || [ -n "${_managed_target:-}" ]; } && [ "$fleet_n" -ge "$FLEET_CAP" ]; then
  # codex-3 (CR review, 2nd panel round, Suggestion): the documented
  # contract is FLEET_CAP_OK=1 specifically; a bare `-n` (non-empty) test
  # would also treat FLEET_CAP_OK=0 or FLEET_CAP_OK=false as an enabled
  # bypass. Compare exactly.
  if [ "${FLEET_CAP_OK:-}" = "1" ]; then
    echo "bank-preflight: fleet at/over cap ($fleet_n/$FLEET_CAP) — FLEET_CAP_OK bypass in effect (launching shell only), proceeding" >&2
  elif [ "$LAUNCH_INTENT" = "1" ]; then
    echo "bank-preflight: fleet at/over cap ($fleet_n/$FLEET_CAP) — skipping worker=$WORKER (bypass: FLEET_CAP_OK=1 in the LAUNCHING shell)" >&2
    _fleet_release_admit "$SLOTS/.admit"
    emit SKIPPED-FLEET
  else
    echo "bank-preflight: fleet at/over cap ($fleet_n/$FLEET_CAP) — not a declared launch (CADENCE_USAGE_LAUNCH unset), reporting only" >&2
  fi
elif [ "$LAUNCH_INTENT" = "1" ] && [ -n "$WORKER" ] && [ "$WORKER" != unknown ] && [ "$_fleet_own_recheck" != true ]; then
  # '/', a leading '.', and
  # ENAMETOOLONG used to all "proceed without a reservation" — restoring,
  # for exactly those names, the concurrent over-admission race this whole
  # mechanism exists to close. A deterministic, bounded hash of $WORKER is
  # always a valid mkdir target: two callers with the identical (unusable)
  # $WORKER hash to the identical key, so mkdir's own EEXIST still catches a
  # genuine duplicate declared launch. Such a reservation is never
  # name-matched by a live session's census entry (its directory name isn't
  # the worker name) — it just counts against the cap and expires by TTL, the
  # same fallback arm-resume.sh's own flattened-path reservation already
  # relies on.
  #
  # the key derivation lives in fleet-reservation-key.sh so
  # arm-resume.sh's exit-trap release resolves the SAME key this reserves under
  # (it used to look up the raw name and miss a hashed reservation). Names over
  # NAME_MAX are now hashed BEFORE the mkdir instead of only after it fails;
  # the resulting key is the one the old retry produced, so a reservation made
  # by an older copy of this script is still found by the new release.
  # codex-6 (this round, kept): a failed `expires` write left a reservation
  # with no readable expiry, which the very next admission's prune pass
  # (unreadable/corrupt metadata) removes immediately — silently reusing the
  # capacity this reservation existed to hold. Refuse and clean up instead
  # of proceeding on an unprotected slot. `pid` (the CALLER's pid, passed
  # through by launchers that set CADENCE_USAGE_CALLER_PID, not this
  # subshell's own $$ — so a release can verify it owns the slot before
  # deleting it) is what arm-resume.sh's release checks ownership against, so
  # a reservation without it could never be released by its owner and would
  # linger to its TTL: its write is gated the same way (CodeRabbit, PR #858).
  _fleet_reserve() { # _fleet_reserve <reservation-dir> -- 0 created, 1 mkdir
    local dir="$1"   # failed (not a dup — e.g. ENAMETOOLONG), 2 duplicate,
    if mkdir "$dir" 2>/dev/null; then    # 3 metadata write failed
      if printf '%s\n' "$(( $(date +%s) + ${FLEET_RESERVE_TTL:-1800} ))" > "$dir/expires" 2>/dev/null &&
         printf '%s\n' "${CADENCE_USAGE_CALLER_PID:-$$}" > "$dir/pid" 2>/dev/null &&
         printf '%s\n' "$LANE" > "$dir/lane" 2>/dev/null; then
        # the raw worker name, for the consume check in the prune
        # pass — the directory name is a hash whenever $WORKER cannot be one
        # directory component. One line, guaranteed by the
        # control-character refusal at the call below. Best-effort by design: it
        # only WIDENS what consumes the reservation, so a failed write falls
        # back to today's dir-name match rather than refusing the launch.
        printf '%s\n' "$WORKER" > "$dir/name" 2>/dev/null || true
        if [ -n "${FLEET_LAUNCH_ATTEMPT:-}" ] && [ -n "${_managed_target:-}" ]; then
          python3 -I "$PREFLIGHT_LIB/fleet_runtime.py" stamp --slot "$dir" \
              --doc "${FLEET_LAUNCH_DOC:-${WORKER_SESSION_DOC:-}}" --manifest "${FLEET_LAUNCH_MANIFEST:-}" --name "$WORKER" \
              --attempt-id "$FLEET_LAUNCH_ATTEMPT" --pid "${CADENCE_USAGE_CALLER_PID:-$$}" >/dev/null
          _fleet_stamp_rc=$?
          if [ "$_fleet_stamp_rc" -ne 0 ]; then
            rm -rf "$dir"
            [ "$_fleet_stamp_rc" -eq 12 ] && return 4
            return 3
          fi
        fi
        # `lane` (written above, refusing admission on failure) keys the
        # api-vs-fleet split, never the worker name: an inherited CADENCE_USAGE_WORKER could
        # escape both caps, and a lost lane file would under-count the api cap.
        return 0
      fi
      rm -rf "$dir" 2>/dev/null
      return 3
    fi
    [ -e "$dir" ] && return 2
    return 1
  }
  # Sourced here, not at the top: only a declared launch needs a key, and a
  # plain bank READ must never be refused over it. Fail closed like the
  # siblings below — a launch this script cannot key is one it cannot count.
  # Sibling of this script (not $REPO/scripts/lib): suites copy the lib dir
  # into an isolated tree whose layout is not the repo's.
  # shellcheck source=scripts/lib/fleet-reservation-key.sh
  . "$(dirname "$0")/fleet-reservation-key.sh" 2>/dev/null || {
    echo "bank-preflight: cannot source $(dirname "$0")/fleet-reservation-key.sh — refusing rather than launch without a countable reservation" >&2
    _fleet_release_admit "$SLOTS/.admit"
    emit SKIPPED-FLEET
  }
  # a newline (or any control character) in the worker name would make
  # the one-line `name` file read back as a different identity ("foo/bar<LF>other"
  # as "foo/bar"). The census never lists such a live name either, so a worker named
  # this could not be consumed anyway — refuse it before it takes a slot.
  case "$WORKER" in
    *[[:cntrl:]]*)
      echo "bank-preflight: worker name contains a control character (newline/tab/...) — refusing rather than reserve a slot under an identity that cannot be matched" >&2
      _fleet_release_admit "$SLOTS/.admit"
      emit SKIPPED-FLEET
      ;;
  esac
  if [ "$(cat "$SLOTS/.admit/pid" 2>/dev/null)" != "$$" ]; then
    echo "bank-preflight: the fleet admission lock ($SLOTS/.admit) was reclaimed before the reservation — refusing" >&2
    _fleet_readmit pre-reserve
  fi
  _fleet_resv_key="$(fleet_reservation_key "$WORKER")"
  _fleet_reserve "$SLOTS/$_fleet_resv_key"
  _fleet_reserve_rc=$?
  if [ "$_fleet_reserve_rc" -eq 1 ]; then
    # `mkdir` failing does NOT mean
    # "already exists" — a WORKER name flattened from a long path can exceed
    # the filesystem's per-component name limit (ENAMETOOLONG), which reads
    # here identically to EEXIST unless distinguished. Retry once with the
    # hashed key, which is always short and always a valid mkdir target. Still
    # reachable on a filesystem whose limit is below 255 bytes (e.g. 143 on
    # ecryptfs) — arm-resume.sh's release tries this key too.
    _fleet_resv_key="$(fleet_hash_key "$WORKER")"
    _fleet_reserve "$SLOTS/$_fleet_resv_key"
    _fleet_reserve_rc=$?
  fi
  case "$_fleet_reserve_rc" in
    0)
      _fleet_admit_hook post-reserve "$SLOTS/$_fleet_resv_key"
      if [ "$(cat "$SLOTS/.admit/pid" 2>/dev/null)" != "$$" ]; then
        if [ "$(cat "$SLOTS/$_fleet_resv_key/pid" 2>/dev/null)" = "${CADENCE_USAGE_CALLER_PID:-$$}" ]; then
          rm -rf "${SLOTS:?}/$_fleet_resv_key"
        fi
        _fleet_readmit post-reserve
      fi
      ;;
    4) _fleet_readmit stamp ;;
    2)
      # name the holder and when it lapses, so this reads as what it is (a slot already held under
      # this worker's name, e.g. by a refused earlier launch), never as a full fleet.
      _fleet_dup_pid="$(cat "$SLOTS/$_fleet_resv_key/pid" 2>/dev/null)"
      _fleet_dup_exp="$(cat "$SLOTS/$_fleet_resv_key/expires" 2>/dev/null)"
      case "$_fleet_dup_pid" in ''|*[!0-9]*) _fleet_dup_pid='?' ;; esac
      case "$_fleet_dup_exp" in ''|*[!0-9]*) _fleet_dup_left='?' ;; *) _fleet_dup_left=$(( 10#$_fleet_dup_exp - $(date +%s) )); [ "$_fleet_dup_left" -ge 0 ] || _fleet_dup_left=0 ;; esac
      echo "bank-preflight: a fleet reservation for worker=$WORKER already exists — refusing as a duplicate declared launch (held by pid $_fleet_dup_pid, expires in ${_fleet_dup_left}s; the fleet itself has room)" >&2
      _fleet_release_admit "$SLOTS/.admit"
      emit SKIPPED-FLEET
      ;;
    3)
      echo "bank-preflight: failed to write reservation metadata (expires/pid) for worker=$WORKER — refusing admission rather than proceed with an unprotected slot" >&2
      _fleet_release_admit "$SLOTS/.admit"
      emit SKIPPED-FLEET
      ;;
    *)
      # proceeding here left the
      # launch unprotected exactly the same way a duplicate (case 2) or a
      # failed metadata write (case 3) would — this process's own reservation
      # never lands, so it cannot count against a concurrent caller's cap
      # decision until its live process shows up in the census, reopening
      # the over-admission race this mechanism exists to close. Refuse like
      # its siblings instead of silently proceeding on filesystem/permission
      # failures that mkdir cannot otherwise distinguish from "already taken".
      echo "bank-preflight: could not create a fleet reservation directory for worker=$WORKER even under a hashed key — refusing rather than proceed without a reservation" >&2
      _fleet_release_admit "$SLOTS/.admit"
      emit SKIPPED-FLEET
      ;;
  esac
fi
# unconditional release here can
# delete a DIFFERENT owner's lock. If the original holder is only PRESUMED
# dead (its pid file was unreadable/corrupt, so the liveness check above could
# not confirm either way) and is in fact still alive and working, it reaches
# this same release line later never knowing it was stolen from — and a bare
# unconditional rm -rf would then delete whatever a THIRD party has since
# legitimately claimed. Every claim path ($$-stamped at
# _fleet_claim_admit/_fleet_steal_stale_admit, both above) writes ITS OWN pid
# into "$admit/pid" the moment it wins the slot, so verifying that pid still
# reads back as $$ before deleting is the same ownership check
# arm-resume.sh's own _arm_fleet_release_pending already uses for its
# reservation release, applied here to the admission lock itself: a mismatch
# means someone else now legitimately owns .admit, and this process has
# nothing left to release. That check now lives in
# _fleet_release_admit (gated, and the removal is a fenced rename, so a
# reclaimer's lock cannot be deleted by a releaser paused after its check) and
# EVERY release site — the early-exit refusals above as well as this final
# one — goes through it. A holder that was reclaimed mid-section re-checks the
# pid before the cap decision and again before the reservation.
if [ "$_fleet_admitted" -eq 1 ]; then
  _fleet_release_admit "$SLOTS/.admit"
fi
_fleet_admit_hook admission-complete "$SLOTS"

# a cache-only, secret-free API credit row, never subscription
# usage or provider authentication. This reader does not reserve paid work.
if [ "$LANE" = api ]; then
  _api_verdict="$(HIMMEL_API_CREDIT_FORMAT=bank node "$REPO/scripts/lib/api-credit-state.mjs" status)" || _api_verdict=BANK-UNKNOWN
  case "$_api_verdict" in
    PROCEED|SKIPPED-BANK|BANK-STALE|BANK-UNKNOWN) emit "$_api_verdict" ;;
    *) emit BANK-UNKNOWN ;;
  esac
fi

# use the shared effective balance (credit vs key cap), never
# the subscription bank. The launcher uses the same floor, default three USD.
if [ "$LANE" = openrouter ]; then
  _or_floor="${OPENROUTER_MIN_CREDIT_USD:-3}"
  is_num "$_or_floor" || _or_floor=3
  _or_cost="$(bash "$REPO/scripts/lanes/openrouter-cost.sh" --raw 2>/dev/null)" || _or_cost=""
  _or_balance="${_or_cost%% *}"
  case "$_or_balance" in
    balance=*:credit|balance=*:key-limit_remaining)
      _or_balance="${_or_balance#balance=}"
      _or_balance="${_or_balance%:*}"
      ;;
    *) _or_balance="" ;;
  esac
  if ! is_num "${_or_balance#-}"; then
    echo "bank-preflight: openrouter effective balance unknown — worker=$WORKER refusing" >&2
    emit BANK-UNKNOWN
  fi
  echo "bank-preflight: openrouter balance=$_or_balance floor=$_or_floor worker=$WORKER" >&2
  if ! awk -v b="$_or_balance" -v f="$_or_floor" 'BEGIN{exit !(b>=f)}'; then
    emit SKIPPED-BANK
  fi
  emit PROCEED
fi

if [ "$LANE" = antigravity-t3 ] || [ "$LANE" = antigravity-t3-design ] || [ "$LANE" = antigravity-t3-creative ]; then
  _agy_bank=""
  if command -v jq >/dev/null 2>&1; then
    _agy_bank="$(jq -r --arg m "${CADENCE_USAGE_MODEL:-}" '.lanes[] | select(.id == "antigravity-t3") | .models[]? | select(.id == $m) | .quota.bank // empty' "$REPO/scripts/lanes/lanes.json" 2>/dev/null)" || _agy_bank=""
  fi
  case "$_agy_bank" in
    antigravity-gemini) _agy_group="Gemini Models" ;;
    antigravity-third-party) _agy_group="Claude and GPT models" ;;
    *)
      echo "bank-preflight: antigravity-t3 model '${CADENCE_USAGE_MODEL:-}' has no quota pool in lanes.json — refusing worker=$WORKER" >&2
      emit SKIPPED-BANK
      ;;
  esac
  _agy_out="$(GEMINI_QUOTA_GROUP="$_agy_group" bash "$PREFLIGHT_LIB/gemini-quota-probe.sh" 2>/dev/null)"
  _agy_rc=$?
  echo "bank-preflight: $LANE pool=$_agy_bank model=$CADENCE_USAGE_MODEL: $(printf '%s\n' "$_agy_out" | tail -n 1) — worker=$WORKER" >&2
  case "$_agy_rc" in
    0) emit PROCEED ;;
    *) emit SKIPPED-BANK ;;
  esac
fi

# claudex lane parks on the codex weekly bank instead of the
# Claude five_hour/seven_day check below — that check governs a different
# bucket entirely, and a claudex worker must never be refused by it. Reads
# scripts/lanes/usage-status.ts's "claudex" row (lane id "claudex", bank
# "codex" in lanes.json) rather than spawning scripts/lanes/codex-usage-probe.ts
# itself (usage-status.ts's own documented contract: the probe is a leaky
# per-call spawn, never called from a preflight). funded -> PROCEED, spent ->
# SKIPPED-BANK (the codex bank equivalent of the Claude over() park below),
# unknown/unreadable -> WARN naming the probe failure and PROCEED (never
# refuse a launch over an unmeasurable claudex bank).
if [ "$LANE" = claudex ]; then
  # same bug class as FLEET_PS_CMD above —
  # an unquoted override word-splits a path containing a space. The
  # DEFAULT genuinely needs word-splitting (it is a command plus flags);
  # an override is a single executable path and must be quoted.
  if [ -n "${CADENCE_USAGE_STATUS_CMD:-}" ]; then
    _claudex_status_line="$("$CADENCE_USAGE_STATUS_CMD" 2>/dev/null | grep -E '^claudex ' | head -1)"
  else
    _claudex_status_line="$(bun "$REPO/scripts/lanes/usage-status.ts" 2>/dev/null | grep -E '^claudex ' | head -1)"
  fi
  _claudex_state="$(printf '%s\n' "$_claudex_status_line" | awk '{print $2}')"
  case "$_claudex_state" in
    funded)
      echo "bank-preflight: claudex lane funded ($_claudex_status_line) — worker=$WORKER proceeding on the codex bank" >&2
      emit PROCEED
      ;;
    spent)
      echo "bank-preflight: claudex lane spent ($_claudex_status_line) — skipping worker=$WORKER" >&2
      emit SKIPPED-BANK
      ;;
    *)
      echo "bank-preflight: claudex lane state unmeasurable/unknown (codex-bank-probe failure or stale cache: run bun $REPO/scripts/lanes/codex-usage-probe.ts) — WARN, proceeding worker=$WORKER" >&2
      emit PROCEED
      ;;
  esac
fi

is_num "$MAX_PCT" || { echo "bank-preflight: invalid CADENCE_USAGE_MAX_PCT '$MAX_PCT'" >&2; emit BANK-UNKNOWN; }
is_int "$MAX_AGE" || { echo "bank-preflight: invalid CADENCE_USAGE_MAX_AGE '$MAX_AGE'" >&2; emit BANK-UNKNOWN; }

# Refresh first. USAGE_OAUTH_TTL=0 is load-bearing: the producer skips the
# fetch when oauth_checked_at is younger than the default 3540s, and the
# drift pair fires 30 min apart — without this, worker 2 is BANK-STALE every
# night. </dev/null is load-bearing too: the producer reads `input=$(cat)`
# and blocks until EOF.
if [ -z "${CADENCE_USAGE_SKIP_REFRESH:-}" ] && [ -f "$PRODUCER" ]; then
  CLAUDE_USAGE_CACHE="$CACHE" USAGE_OAUTH_TTL=0 USAGE_PRODUCER_CALLER="bank-preflight/${WORKER:-unknown}" \
    bash "$PRODUCER" </dev/null >/dev/null 2>&1 || true
fi

command -v jq >/dev/null 2>&1 || { echo "bank-preflight: jq missing" >&2; emit BANK-UNKNOWN; }
[ -f "$CACHE" ] || { echo "bank-preflight: no cache at $CACHE" >&2; emit BANK-UNKNOWN; }

# One jq process keeps the cadence guard inside the held-stdin regression's
# 3s bound on Git Bash, where each extra process launch is comparatively slow.
{
  IFS= read -r fh
  IFS= read -r sd
  IFS= read -r xu
  IFS= read -r stamp
} < <(jq -r '
  # Every field is emitted as exactly one line: a number, or a string that is
  # wholly digits/dots (\A..\z, since $ matches before a trailing newline).
  # Anything else — notably a string holding a newline, which would shift later
  # fields — becomes "!" (present but malformed, never numeric) and falls to the
  # BANK-UNKNOWN / BANK-STALE path. Absent or null stays "" (a missing window).
  def one: if type == "number" then tostring
           elif type == "string" and test("\\A[0-9.]+\\z") then .
           else "!" end;
  (.five_hour.utilization | if . == null then "" else one end),
  (.seven_day.utilization | if . == null then "" else one end),
  (.extra_usage.utilization | if . == null then "" else one end),
  (.primaries_refreshed_at | if . == null then "" else one end)
  ' "$CACHE" 2>/dev/null)
# Process-substitution output is CRLF-translated by some Git Bash builds.
fh=${fh%$'\r'}; sd=${sd%$'\r'}; xu=${xu%$'\r'}; stamp=${stamp%$'\r'}

usable=0
is_num "$fh" && usable=$((usable+1))
is_num "$sd" && usable=$((usable+1))
[ "$usable" -gt 0 ] || { echo "bank-preflight: no usable primary" >&2; emit BANK-UNKNOWN; }
# A present-but-malformed primary is corrupt data, not a missing window: refuse
# rather than let the other primary carry the verdict alone.
if { [ -n "$fh" ] && ! is_num "$fh"; } || { [ -n "$sd" ] && ! is_num "$sd"; }; then
  echo "bank-preflight: malformed primary" >&2; emit BANK-UNKNOWN
fi

# a cache stamped by a different account is unusable here for
# the same reason "no usable primary" is above — don't gate on someone
# else's numbers. A missing/unreadable helper degrades to "can't tell",
# treated the same as a mismatch.
_id_lib="$REPO/scripts/lib/usage-cache-identity.sh"
# shellcheck source=usage-cache-identity.sh
# shellcheck disable=SC1090,SC1091
{ [ -r "$_id_lib" ] && . "$_id_lib"; } 2>/dev/null || usage_cache_account_mismatch() { return 0; }
if [ -z "${CLAUDE_ACCOUNT_CONFIG:-}" ] && [ -n "${CLAUDE_CONFIG_DIR:-}" ] && [ -r "$CLAUDE_CONFIG_DIR/.claude.json" ]; then
  CLAUDE_ACCOUNT_CONFIG="$CLAUDE_CONFIG_DIR/.claude.json"
fi
usage_cache_account_mismatch "$CACHE" && { echo "bank-preflight: usage cache account does not match the current session" >&2; emit BANK-UNKNOWN; }

# Staleness keys on primaries_refreshed_at, NOT file mtime. The producer only
# advances this aggregate stamp when seven_day is valid and five_hour is either
# valid or an empty window the source sent (no active 5-hour window); a missing
# or malformed window and extra_usage-only writes preserve the prior stamp.
is_int "$stamp" || { echo "bank-preflight: no usable primaries_refreshed_at" >&2; emit BANK-STALE; }
# 10# forces base-10: a leading-zero stamp ("0123") would otherwise be read as
# octal and a value like "089" errors outright. Not reachable from the real
# producer (--argjson integer), but it fails open loudly rather than quietly.
# 15 digits bounds the arithmetic below inside 64-bit; longer wraps.
[ "${#stamp}" -le 15 ] || { echo "bank-preflight: oversized primaries_refreshed_at" >&2; emit BANK-STALE; }
stamp=$((10#$stamp))
age=$(( $(date +%s) - stamp ))
if [ "$age" -lt 0 ] || [ "$age" -gt "$MAX_AGE" ]; then
  echo "bank-preflight: primaries ${age}s old (max ${MAX_AGE})" >&2
  emit BANK-STALE
fi

[ "$usable" -eq 2 ] || echo "bank-preflight: degraded — one primary unusable" >&2

# print the codex bank on the same line, so a chief tick shows
# which bucket is scarce. Informational ONLY — nothing below reads it, so no
# codex state (missing, stale, failing, hung) can change a verdict or the rc.
# Same source and spelling as tick.sh's `codex=` field: the cache-only claudex
# row of scripts/lanes/usage-status.ts (it reads what codex-usage-probe.ts wrote
# and never spawns the probe itself), as `5h<n>/wk<n>` (`5hnone` when only the
# weekly window is reported), else `?`. Bounded by
# CADENCE_USAGE_CODEX_TIMEOUT (default 5s) through the repo's `timeout` resolver;
# with no timeout binary the read is SKIPPED rather than run unbounded.
_codex_bank_figure() {
  local _bound="${CADENCE_USAGE_CODEX_TIMEOUT:-5}" _out _line _c5 _cw
  is_int "$_bound" && [ "$_bound" -gt 0 ] || _bound=5
  # shellcheck source=scripts/lib/timeout-bin.sh
  . "$(dirname "$0")/timeout-bin.sh" 2>/dev/null || _TIMEOUT_BIN=""
  [ -n "${_TIMEOUT_BIN:-}" ] || { printf '?'; return 0; }
  if [ -n "${CADENCE_USAGE_STATUS_CMD:-}" ]; then
    _out="$("$_TIMEOUT_BIN" -k 1 "$_bound" "$CADENCE_USAGE_STATUS_CMD" </dev/null 2>/dev/null)" || { printf '?'; return 0; }
  else
    _out="$("$_TIMEOUT_BIN" -k 1 "$_bound" bun "$REPO/scripts/lanes/usage-status.ts" </dev/null 2>/dev/null)" || { printf '?'; return 0; }
  fi
  # a probe that exits non-zero (failed or killed by the bound) is `?` even if
  # it printed a row first — the exit status is checked, not just the output
  _line="$(printf '%s\n' "$_out" | grep -E '^claudex ' | head -1)"
  _c5="$(printf '%s\n' "$_line" | sed -n 's/.*5h used=\([0-9][0-9.]*\)%.*/\1/p')"
  _cw="$(printf '%s\n' "$_line" | sed -n 's/.*weekly used=\([0-9][0-9.]*\)%.*/\1/p')"
  if [ -n "$_c5" ] || [ -n "$_cw" ]; then
    # A measured row with a weekly window but no 5h window is an account with
    # no 5h limit, so it reads `none`; `?` stays for a missing weekly.
    if [ -z "$_c5" ] && [ -n "$_cw" ]; then _c5=none; fi
    printf '5h%s/wk%s' "${_c5:-?}" "${_cw:-?}"
  else
    printf '?'
  fi
}
codex_fig="$(_codex_bank_figure 2>/dev/null)" || codex_fig=""
[ -n "$codex_fig" ] || codex_fig='?'
echo "bank-preflight: worker=$WORKER five_hour=${fh:-n/a} seven_day=${sd:-n/a} extra_usage=${xu:-n/a} age=${age}s codex=${codex_fig}" >&2

over() { is_num "$1" && awk -v a="$1" -v b="$MAX_PCT" 'BEGIN{exit !(a>=b)}'; }
# per-window checks. A valid operator lift (usage-lift.sh) skips ONLY
# the seven_day comparison; five_hour still binds. A missing, expired or
# malformed lift, or a window lift set on another account, is no lift
# (usage_lift_valid fails toward the ceiling); a standing lift follows the login.
lift=false lift_followed=false
# shellcheck source=usage-lift.sh
# shellcheck disable=SC1091
if { . "$REPO/scripts/lib/usage-lift.sh"; } 2>/dev/null && usage_lift_valid "$CACHE"; then
  lift=true
  [ "${USAGE_LIFT_FOLLOWED:-false}" = true ] && lift_followed=true
  # Standing operator policy spends both banks to 100 by default. Explicit
  # CADENCE_USAGE_MAX_PCT still controls five_hour; neither bank spends extra_usage.
  if [ "$USAGE_LIFT_STANDING" = true ] && [ -z "${CADENCE_USAGE_MAX_PCT:-}" ]; then MAX_PCT=100; fi
fi
over_fh=false; over_sd=false
over "$fh" && over_fh=true
if [ "$lift" = true ]; then
  # A lift spends the remaining bank, never extra_usage: a full seven_day still refuses.
  is_num "$sd" && awk -v a="$sd" 'BEGIN{exit !(a>=100)}' && over_sd=true
else
  over "$sd" && over_sd=true
fi
if [ "$over_fh" = true ] || [ "$over_sd" = true ]; then
  echo "bank-preflight: at/over ${MAX_PCT}% — skipping worker=$WORKER" >&2
  emit SKIPPED-BANK
fi

if is_num "$sd"; then
  _burst_file="$(dirname -- "$CACHE")/usage-burst-history.tsv"
  _burst_default=3
  _burst_cap="${CADENCE_USAGE_BURST_CAP-$_burst_default}"
  if [ "$_burst_cap" != off ] && ! is_num "$_burst_cap"; then
    printf 'bank-preflight: warning: invalid CADENCE_USAGE_BURST_CAP=%q, using default %s points\n' \
      "$_burst_cap" "$_burst_default" >&2
    _burst_cap="$_burst_default"
  fi
  _burst_now=$(date +%s)
  _burst_base="$(awk -v lo="$((_burst_now - 3600))" -v hi="$_burst_now" \
    '$1 ~ /^[0-9]+$/ && $2 ~ /^[0-9]+(\.[0-9]+)?$/ && $1 >= lo && $1 <= hi { if (m == "" || $2 + 0 < m + 0) m = $2 } END { print m }' "$_burst_file" 2>/dev/null)"
  {
    awk -v lo="$((_burst_now - 3600))" -v hi="$_burst_now" \
      '$1 ~ /^[0-9]+$/ && $2 ~ /^[0-9]+(\.[0-9]+)?$/ && $1 >= lo && $1 <= hi' "$_burst_file" 2>/dev/null
    printf '%s %s\n' "$_burst_now" "$sd"
  } | { . "$REPO/scripts/lib/prim.sh" && atomic_write "$_burst_file"; } 2>/dev/null || true
  if [ "$_burst_cap" != off ] && ! is_num "$fh" && [ -n "$_burst_base" ] &&
     awk -v a="$sd" -v b="$_burst_base" -v c="$_burst_cap" 'BEGIN{exit !(a-b>c)}'; then
    echo "bank-preflight: seven_day rose ${_burst_base}% to ${sd}% within the hour with no five_hour reading, over the CADENCE_USAGE_BURST_CAP of ${_burst_cap} points — skipping worker=$WORKER" >&2
    emit SKIPPED-BANK "$_burst_base"
  fi
fi
emit PROCEED
