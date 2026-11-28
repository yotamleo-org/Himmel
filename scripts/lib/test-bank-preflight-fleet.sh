#!/usr/bin/env bash
# test-bank-preflight-fleet.sh — RED-first suite for the atomic
# admission + reservation mechanism that closes the arm-time TOCTOU race:
# two concurrent declared launches both observing the fleet under cap and
# both proceeding, pushing the fleet over HIMMEL_FLEET_CAP (deferred from an earlier
# /pr-check).
#
# SUT is a variable (FLEET_SUT) — not a hardcoded path — so this SAME suite
# can run unmodified against the pre-fix script to produce genuine RED
# evidence (both concurrent launches PROCEED there: no reservation mechanism
# exists to make the second call see the first's claim) and against the
# fixed script for GREEN. Chief ruling (HIMMEL-nextleg-2026-09-13D,
# 2026-09-13): write case (a) first, run it RED against the pre-fix copy,
# THEN implement — RED and GREEN both go in the PR body side by side.
#
# Platform: the atomic mkdir admission/reservation mechanism it exercises
# is a POSIX tmpfs (${XDG_RUNTIME_DIR:-/tmp}/himmel-fleet-<uid>) construct.
# shellcheck disable=SC2016
set -uo pipefail
REPO="$(cd "$(dirname "$0")/../.." && pwd)"
SUT="${FLEET_SUT:-$REPO/scripts/lib/usage-preflight.sh}"
PASS=0; FAIL=0
# codex-7 (this round): an unchecked mktemp failure leaves $W empty under
# `set -u`-adjacent `-o pipefail` (no `-e` here) — every later fixture path
# would then target the filesystem root instead of failing loudly.
W="$(mktemp -d -t bank-preflight-fleet.XXXXXX)" || { echo "FAIL - could not create scratch dir via mktemp" >&2; exit 1; }
if [ -z "$W" ] || [ ! -d "$W" ]; then echo "FAIL - mktemp returned an empty/invalid scratch dir" >&2; exit 1; fi
trap 'rm -rf "$W"' EXIT
NOW="$(date +%s)"
unset FLEET_LAUNCH_WORKER_INTENT FLEET_LAUNCH_ATTEMPT FLEET_LAUNCH_DOC FLEET_LAUNCH_MANIFEST \
  HIMMEL_CONSOLE_LEG WORKER_SESSION_PROFILE WORKER_SESSION_DOC WORKER_SESSION_ATTEMPT_ID

# hermetic identity so the cache fixture below matches the
# current session -- this suite is about the reservation race, not identity.
export HOME="$W/home"; mkdir -p "$HOME/.himmel"
printf '%s' '{"oauthAccount":{"accountUuid":"uuid-fleet-test"}}' > "$HOME/.claude.json"
# The fleet cap is gate policy, read from this HOME's config.json, never the env.
export HIMMEL_POLICY_FOLLOWS_HOME=1
printf '{"policy":{"HIMMEL_FLEET_CAP":4}}\n' > "$HOME/.himmel/config.json"
# shellcheck source=usage-cache-identity.sh
# shellcheck disable=SC1091
. "$REPO/scripts/lib/usage-cache-identity.sh"
ACCT="$(current_account_hash)"

HEALTHY_CACHE="{\"five_hour\":{\"utilization\":10},\"seven_day\":{\"utilization\":20},\"primaries_refreshed_at\":$NOW,\"account\":\"$ACCT\"}"
printf '%s' "$HEALTHY_CACHE" > "$W/c.json"

check() { if [ "$2" = "$3" ]; then PASS=$((PASS+1)); echo "ok - $1";
  else FAIL=$((FAIL+1)); echo "FAIL - $1: expected '$2' got '$3'"; fi; }

# mk_ps_stub <dir> <pid:comm:argv> ... — same shape as test-bank-preflight.sh's
# own fixture builder, kept independent here (this suite must run standalone
# and unmodified against the pre-fix script, which predates that helper's
# current form).
mk_ps_stub() {
  local dir="$1"; shift
  mkdir -p "$dir/proc"
  local data="$dir/ps.data" entry pid comm argv
  : > "$data"
  for entry in "$@"; do
    pid="${entry%%:*}"; entry="${entry#*:}"
    comm="${entry%%:*}"; argv="${entry#*:}"
    printf '%s %s\n' "$pid" "$argv" >> "$data"
    mkdir -p "$dir/proc/$pid"
    printf '%s' "$comm" > "$dir/proc/$pid/comm"
  done
  printf '%s\n' '#!/usr/bin/env bash' "cat '$data'" > "$dir/ps"
  chmod +x "$dir/ps"
}

# run_pf <slots-dir> <proc-dir> <extra env assignments...> — invokes the SUT
# with a healthy bank cache (so a PROCEED/SKIPPED-FLEET verdict is never
# masked by an unrelated BANK-* verdict) and prints its stdout verdict.
run_pf() {
  local slots="$1" dir="$2"; shift 2
  # FLEET_CAP_OK/CADENCE_USAGE_LAUNCH
  # default to empty here, BEFORE "$@" — an ambient export of either in the
  # invoking shell/CI would otherwise leak through `env`'s inherited
  # environment and silently invalidate a refusal case or turn an
  # informational case into a launch. "$@" comes after, so a case's own
  # explicit assignment still overrides these defaults (env: later
  # duplicate assignments win).
  # The suite is the simulated launcher and remains alive between calls.
  # A default preflight-subshell owner would correctly be reclaimed as dead.
  env FLEET_CAP_OK= CADENCE_USAGE_LAUNCH= CADENCE_USAGE_CALLER_PID="$$" "$@" HIMMEL_FLEET_SLOTS="$slots" FLEET_PS_CMD="$dir/ps" FLEET_PROC="$dir/proc" \
    CADENCE_USAGE_CACHE="$W/c.json" CADENCE_USAGE_SKIP_REFRESH=1 CADENCE_USAGE_LEDGER="$W/ledger.jsonl" \
    bash "$SUT" </dev/null 2>>"$W/err.log"
}

p0="$W/ps0"; mk_ps_stub "$p0"
p3="$W/ps3"; mk_ps_stub "$p3" \
  '9001:claude:--model claude-opus-5 -n HIMMEL-t1000-worker load doc' \
  '9002:claude:--model claude-opus-5 -n HIMMEL-t1001-worker load doc' \
  '9003:claude:--model claude-opus-5 -n HIMMEL-t1002-worker load doc'

# --- (a) cap 4, 3 live, TWO CONCURRENT declared launches -> exactly one
# PROCEED, one SKIPPED-FLEET. This is the case the chief asked to see RED
# first: on the pre-fix script there is no serialisation/reservation at all,
# so both concurrent calls independently read the SAME static 3-live count,
# both find it under cap, and both PROCEED — the fleet then actually lands
# at 5 once both go live. The fixed script's atomic `.admit` critical section
# makes the SECOND caller observe the FIRST caller's reservation.
slots_a="$(mktemp -d "$W/slots-a.XXXXXX")" || { echo "FAIL - could not create slots-a scratch dir" >&2; exit 1; }
out_a="$W/out_a"; out_b="$W/out_b"
( run_pf "$slots_a" "$p3" CADENCE_USAGE_LAUNCH=1 CADENCE_USAGE_WORKER=HIMMEL-t9001-fleetA HIMMEL_FLEET_CAP=4 > "$out_a" ) &
pid_a=$!
( run_pf "$slots_a" "$p3" CADENCE_USAGE_LAUNCH=1 CADENCE_USAGE_WORKER=HIMMEL-t9002-fleetB HIMMEL_FLEET_CAP=4 > "$out_b" ) &
pid_b=$!
wait "$pid_a" "$pid_b"
va="$(cat "$out_a")"; vb="$(cat "$out_b")"
proceeds=0; skips=0
for v in "$va" "$vb"; do
  case "$v" in
    PROCEED) proceeds=$((proceeds+1)) ;;
    SKIPPED-FLEET) skips=$((skips+1)) ;;
  esac
done
check "(a) cap 4, 3 live, two concurrent declared launches -> exactly one PROCEED, one SKIPPED-FLEET (worker-a=$va worker-b=$vb)" "1 1" "$proceeds $skips"

# --- (b) a reservation is consumed once a live session with its name
# appears — the count must not double (live session + its own now-stale
# reservation both counted would silently shrink real headroom).
slots_b="$(mktemp -d "$W/slots-b.XXXXXX")" || { echo "FAIL - could not create slots-b scratch dir" >&2; exit 1; }
p2="$W/ps2"; mk_ps_stub "$p2" \
  '9001:claude:--model claude-opus-5 -n HIMMEL-t1000-worker load doc' \
  '9002:claude:--model claude-opus-5 -n HIMMEL-t1001-worker load doc'
before_b="$(run_pf "$slots_b" "$p2" CADENCE_USAGE_LAUNCH=1 CADENCE_USAGE_WORKER=HIMMEL-t9003-consumeme HIMMEL_FLEET_CAP=4)"
check "(b) setup: declared launch under cap -> PROCEED, reservation created" PROCEED "$before_b"
p3live="$W/ps3live"; mk_ps_stub "$p3live" \
  '9001:claude:--model claude-opus-5 -n HIMMEL-t1000-worker load doc' \
  '9002:claude:--model claude-opus-5 -n HIMMEL-t1001-worker load doc' \
  '9003:claude:--model claude-opus-5 -n HIMMEL-t9003-consumeme load doc'
: > "$W/err.log"
after_b="$(run_pf "$slots_b" "$p3live" HIMMEL_FLEET_CAP=4)"
check "(b) informational read after the reserved worker goes live -> PROCEED" PROCEED "$after_b"
if grep -q 'FLEET native=3 claudex=0 openrouter=0 reserved=0 total=3/4' "$W/err.log" 2>/dev/null; then
  PASS=$((PASS+1)); echo "ok - (b) live session consumes its own reservation (reserved=0, not double-counted)"
else
  FAIL=$((FAIL+1)); echo "FAIL - (b) reservation not consumed by the matching live session"; grep 'FLEET ' "$W/err.log" || true
fi

# --- (c) an expired reservation is pruned, not counted forever.
slots_c="$(mktemp -d "$W/slots-c.XXXXXX")" || { echo "FAIL - could not create slots-c scratch dir" >&2; exit 1; }
mkdir -p "$slots_c/HIMMEL-t9004-expiredleg"
printf '%s\n' "$((NOW - 10))" > "$slots_c/HIMMEL-t9004-expiredleg/expires"
printf '%s\n' "$$" > "$slots_c/HIMMEL-t9004-expiredleg/pid"
: > "$W/err.log"
c_out="$(run_pf "$slots_c" "$p0" HIMMEL_FLEET_CAP=4)"
check "(c) expired reservation present, 0 live, cap 4 -> PROCEED" PROCEED "$c_out"
if grep -q 'FLEET native=0 claudex=0 openrouter=0 reserved=0 total=0/4' "$W/err.log" 2>/dev/null; then
  PASS=$((PASS+1)); echo "ok - (c) expired reservation pruned from the count"
else
  FAIL=$((FAIL+1)); echo "FAIL - (c) expired reservation still counted"; grep 'FLEET ' "$W/err.log" || true
fi
if [ -d "$slots_c/HIMMEL-t9004-expiredleg" ]; then
  FAIL=$((FAIL+1)); echo "FAIL - (c) expired reservation directory not removed from disk"
else
  PASS=$((PASS+1)); echo "ok - (c) expired reservation directory removed from disk"
fi

# --- (d) a stale .admit (mtime > FLEET_ADMIT_STALE_SECS) is reclaimed via
# rename-then-verify, not left to wedge every future call permanently.
slots_d="$(mktemp -d "$W/slots-d.XXXXXX")" || { echo "FAIL - could not create slots-d scratch dir" >&2; exit 1; }
mkdir -p "$slots_d/.admit"
printf '%s\n' "$((NOW - 61))" > "$slots_d/.admit/acquired"
: > "$W/err.log"
d_out="$(run_pf "$slots_d" "$p0" HIMMEL_FLEET_CAP=4)"
check "(d) stale .admit (61s old), 0 live, cap 4 -> PROCEED (reclaimed, not wedged)" PROCEED "$d_out"
if grep -q 'could not acquire the fleet admission lock' "$W/err.log" 2>/dev/null; then
  FAIL=$((FAIL+1)); echo "FAIL - (d) stale .admit was not reclaimed (lock-acquire failure logged)"
else
  PASS=$((PASS+1)); echo "ok - (d) stale .admit reclaimed without a lock-acquire failure"
fi
if [ -d "$slots_d/.admit" ]; then
  FAIL=$((FAIL+1)); echo "FAIL - (d) .admit left behind after the call completed"
else
  PASS=$((PASS+1)); echo "ok - (d) .admit released after the call completed"
fi

# --- (e) an informational run (no CADENCE_USAGE_LAUNCH) counts reservations
# in the FLEET line but must never CREATE one of its own.
slots_e="$(mktemp -d "$W/slots-e.XXXXXX")" || { echo "FAIL - could not create slots-e scratch dir" >&2; exit 1; }
e_out="$(run_pf "$slots_e" "$p3" CADENCE_USAGE_WORKER=HIMMEL-t9005-infoleg HIMMEL_FLEET_CAP=4)"
check "(e) informational read (no CADENCE_USAGE_LAUNCH), 3 live, cap 4 -> PROCEED" PROCEED "$e_out"
# Portable count of reservation dirs (no find -mindepth/-maxdepth): the
# glob's default no-dotglob behaviour already excludes .admit, matching
# usage-preflight.sh's own `for … in "$SLOTS"/*/` census idiom (~line 299).
e_entries=0
for _e_dir in "$slots_e"/*/; do
  [ -d "$_e_dir" ] || continue
  e_entries=$((e_entries + 1))
done
check "(e) informational read creates no reservation directory" 0 "$e_entries"

# --- (f) a second declared launch of the SAME name is refused as a
# duplicate — with HEADROOM available (distinct from the at/over-cap
# refusal in case (a)), exercising the dedicated `mkdir $SLOTS/$WORKER`
# duplicate-name branch specifically.
slots_f="$(mktemp -d "$W/slots-f.XXXXXX")" || { echo "FAIL - could not create slots-f scratch dir" >&2; exit 1; }
f_first="$(run_pf "$slots_f" "$p0" CADENCE_USAGE_LAUNCH=1 CADENCE_USAGE_WORKER=HIMMEL-t9006-dupleg HIMMEL_FLEET_CAP=4)"
check "(f) setup: first declared launch, 0 live, cap 4 -> PROCEED" PROCEED "$f_first"
: > "$W/err.log"
f_second="$(run_pf "$slots_f" "$p0" CADENCE_USAGE_LAUNCH=1 CADENCE_USAGE_WORKER=HIMMEL-t9006-dupleg HIMMEL_FLEET_CAP=4)"
check "(f) same-name second declared launch, well under cap -> SKIPPED-FLEET (duplicate)" SKIPPED-FLEET "$f_second"
if grep -q 'already exists — refusing as a duplicate declared launch' "$W/err.log" 2>/dev/null; then
  PASS=$((PASS+1)); echo "ok - (f) refused via the duplicate-reservation-name branch, not the at/over-cap branch"
else
  FAIL=$((FAIL+1)); echo "FAIL - (f) duplicate refusal did not name the duplicate-reservation reason"
fi
# the duplicate refusal names itself (who holds the slot, when it lapses) and never reads as the
# fleet cap, so a chief seeing it at fleet 8/50 is not sent hunting for a full fleet.
if grep -q 'held by pid [0-9?]*, expires in [0-9?]*s' "$W/err.log" 2>/dev/null; then
  PASS=$((PASS+1)); echo "ok - (f2) the duplicate refusal names the holder pid and the seconds until it lapses"
else
  FAIL=$((FAIL+1)); echo "FAIL - (f2) the duplicate refusal does not name the holder and expiry"; cat "$W/err.log"
fi
if grep -q 'fleet-size cap reached' "$W/err.log" 2>/dev/null; then
  FAIL=$((FAIL+1)); echo "FAIL - (f2) the duplicate refusal says 'fleet-size cap reached'"
else
  PASS=$((PASS+1)); echo "ok - (f2) the duplicate refusal does not say 'fleet-size cap reached'"
fi
# control: a genuine at-cap refusal still reads as the fleet cap and never as a duplicate
slots_f3="$(mktemp -d "$W/slots-f3.XXXXXX")" || { echo "FAIL - could not create slots-f3 scratch dir" >&2; exit 1; }
: > "$W/err.log"
p4_f3="$W/ps4-f3"; mk_ps_stub "$p4_f3" \
  '9001:claude:--model claude-opus-5 -n HIMMEL-t1000-worker load doc' \
  '9002:claude:--model claude-opus-5 -n HIMMEL-t1001-worker load doc' \
  '9003:claude:--model claude-opus-5 -n HIMMEL-t1002-worker load doc' \
  '9004:claude:--model claude-opus-5 -n HIMMEL-t1003-worker load doc'
f3_out="$(run_pf "$slots_f3" "$p4_f3" CADENCE_USAGE_LAUNCH=1 CADENCE_USAGE_WORKER=fleetcapleg HIMMEL_FLEET_CAP=4)"
check "(f3) control: 4 live, cap 4, a declared launch -> SKIPPED-FLEET" SKIPPED-FLEET "$f3_out"
if grep -q 'fleet at/over cap' "$W/err.log" 2>/dev/null && ! grep -q 'duplicate' "$W/err.log" 2>/dev/null; then
  PASS=$((PASS+1)); echo "ok - (f3) control: a genuine cap refusal still names the fleet cap, not a duplicate"
else
  FAIL=$((FAIL+1)); echo "FAIL - (f3) control: the cap refusal text changed"; cat "$W/err.log"
fi

# --- (g) `mkdir "$SLOTS/$WORKER"`
# failing does NOT mean "already exists" — a name exceeding the filesystem's
# per-component NAME_MAX (ENAMETOOLONG) reads identically to EEXIST unless
# distinguished, and misclassified a legitimate, unique launch as a refused
# duplicate. On the pre-fix script this is genuine RED: mkdir fails, the
# lone `else` branch assumes duplication and emits SKIPPED-FLEET with the
# "already exists" message even though `$SLOTS/$WORKER` never existed. codex-3
# (4th panel round): the fix now retries under a bounded hashed key rather
# than proceeding with no reservation at all — still not misread as a
# duplicate, but now actually counted against the cap.
slots_g="$(mktemp -d "$W/slots-g.XXXXXX")" || { echo "FAIL - could not create slots-g scratch dir" >&2; exit 1; }
g_longleg="$(printf 'x%.0s' $(seq 1 300))"
: > "$W/err.log"
g_out="$(run_pf "$slots_g" "$p0" CADENCE_USAGE_LAUNCH=1 CADENCE_USAGE_WORKER="$g_longleg" HIMMEL_FLEET_CAP=4)"
check "(g) mkdir fails on an over-length worker name (ENAMETOOLONG), 0 live, cap 4 -> PROCEED (not misread as a duplicate)" PROCEED "$g_out"
if grep -q 'already exists — refusing as a duplicate declared launch' "$W/err.log" 2>/dev/null; then
  FAIL=$((FAIL+1)); echo "FAIL - (g) ENAMETOOLONG was misreported as a duplicate reservation"
else
  PASS=$((PASS+1)); echo "ok - (g) ENAMETOOLONG not misreported as a duplicate reservation"
fi
if [ -e "$slots_g/$g_longleg" ]; then
  FAIL=$((FAIL+1)); echo "FAIL - (g) an over-length reservation dir should never exist on disk"
else
  PASS=$((PASS+1)); echo "ok - (g) no reservation directory left behind for the over-length name"
fi
# ENAMETOOLONG no longer means
# "proceed without a reservation" — a bounded hash of the worker name is always
# a valid mkdir target, so this launch still gets counted against the cap.
g_hashkey="$(printf '%s' "$g_longleg" | cksum | awk '{print $1}')"
if [ -f "$slots_g/$g_hashkey/expires" ]; then
  PASS=$((PASS+1)); echo "ok - (g) reserves under a bounded hashed key instead of proceeding uncounted"
else
  FAIL=$((FAIL+1)); echo "FAIL - (g) no hashed-key reservation created for the over-length name"
fi

# --- (h) a stale .admit
# (age past FLEET_ADMIT_STALE_SECS) whose recorded pid is still LIVE must
# never be reclaimed by age alone — reclaiming out from under a still-running
# holder loses mutual exclusion outright. Use the test's own $$ (guaranteed
# live for the duration of this call) as the "held" pid, and shrink the retry
# budget so the call fails fast instead of waiting out the default
# 100 x 0.05s window.
slots_h="$(mktemp -d "$W/slots-h.XXXXXX")" || { echo "FAIL - could not create slots-h scratch dir" >&2; exit 1; }
mkdir -p "$slots_h/.admit"
printf '%s\n' "$((NOW - 61))" > "$slots_h/.admit/acquired"
printf '%s\n' "$$" > "$slots_h/.admit/pid"
admit_before="$(cat "$slots_h/.admit/acquired") $(cat "$slots_h/.admit/pid")"
: > "$W/err.log"
h_out="$(run_pf "$slots_h" "$p0" CADENCE_USAGE_LAUNCH=1 CADENCE_USAGE_WORKER=HIMMEL-t9007-livepid HIMMEL_FLEET_CAP=4 FLEET_ADMIT_LAUNCH_WAIT_SECS=0 FLEET_ADMIT_RETRY_ITERS=3 FLEET_ADMIT_RETRY_SLEEP=0.01)"
check "(h) stale .admit (61s old) held by a LIVE pid -> not reclaimed, SKIPPED-FLEET after retries" SKIPPED-FLEET "$h_out"
admit_after="$(cat "$slots_h/.admit/acquired" 2>/dev/null) $(cat "$slots_h/.admit/pid" 2>/dev/null)"
check "(h) .admit acquired/pid files untouched (no steal attempted against a live holder)" "$admit_before" "$admit_after"

# --- (i) / (i2) a transient failure
# of the IN-LOCK re-census (the second _fleet_census call, made after the
# pre-lock snapshot already succeeded) used to fall back to the pre-lock
# snapshot silently and admit on it. A ps stub that succeeds on its first
# invocation (the pre-lock census) and fails on its second (the in-lock
# re-census) reproduces exactly that gap.
mk_ps_fail_second_stub() {
  local dir="$1" cnt="$2"
  mkdir -p "$dir/proc"
  printf '0\n' > "$cnt"
  cat > "$dir/ps" <<STUB_EOF
#!/usr/bin/env bash
n=\$(cat '$cnt' 2>/dev/null || echo 0)
n=\$((n + 1))
printf '%s\n' "\$n" > '$cnt'
if [ "\$n" -ge 2 ]; then
  echo "stub: simulated ps failure on invocation \$n" >&2
  exit 1
fi
exit 0
STUB_EOF
  chmod +x "$dir/ps"
}

slots_i="$(mktemp -d "$W/slots-i.XXXXXX")" || { echo "FAIL - could not create slots-i scratch dir" >&2; exit 1; }
cnt_i="$W/ps-count-i"
pi="$W/ps-i"; mk_ps_fail_second_stub "$pi" "$cnt_i"
: > "$W/err.log"
i_out="$(run_pf "$slots_i" "$pi" CADENCE_USAGE_LAUNCH=1 CADENCE_USAGE_WORKER=HIMMEL-t9008-censusfail HIMMEL_FLEET_CAP=4)"
check "(i) in-lock census failure, 0 live, cap 4 -> SKIPPED-FLEET (refuses rather than admit on the stale pre-lock snapshot)" SKIPPED-FLEET "$i_out"
if grep -q 'in-lock fleet census failed' "$W/err.log" 2>/dev/null; then
  PASS=$((PASS+1)); echo "ok - (i) reports the in-lock-census-failed diagnosis"
else
  FAIL=$((FAIL+1)); echo "FAIL - (i) missing the in-lock-census-failed diagnosis"; grep 'bank-preflight' "$W/err.log" || true
fi
i_entries=0
for _i_dir in "$slots_i"/*/; do
  [ -d "$_i_dir" ] || continue
  [ "$(basename "$_i_dir")" = .admit ] && continue
  i_entries=$((i_entries + 1))
done
check "(i) no reservation created when the in-lock census fails" 0 "$i_entries"

# --- (i2) the same in-lock census failure, but with the documented
# FLEET_CAP_OK=1 bypass in effect -> must still PROCEED.
slots_i2="$(mktemp -d "$W/slots-i2.XXXXXX")" || { echo "FAIL - could not create slots-i2 scratch dir" >&2; exit 1; }
cnt_i2="$W/ps-count-i2"
pi2="$W/ps-i2"; mk_ps_fail_second_stub "$pi2" "$cnt_i2"
i2_out="$(run_pf "$slots_i2" "$pi2" CADENCE_USAGE_LAUNCH=1 CADENCE_USAGE_WORKER=HIMMEL-t9009-censusfailbypass HIMMEL_FLEET_CAP=4 FLEET_CAP_OK=1)"
check "(i2) in-lock census failure with FLEET_CAP_OK=1 -> PROCEED (bypass still applies)" PROCEED "$i2_out"

# --- (j) a worker name beginning with
# '.' is a valid `mkdir` target but invisible to the reservation census glob
# ("$SLOTS"/*/, no dotglob) — such a reservation would exist on disk yet
# never count against the cap. codex-3 (4th panel round): rather than
# proceeding with NO reservation (which reopened the over-admission race this
# mechanism exists to close), it is now reserved under a bounded hashed key —
# never the raw dot-prefixed name, so it stays invisible to the same glob
# for the right reason (it isn't stored there at all), while still counting
# against the cap and expiring by TTL.
slots_j="$(mktemp -d "$W/slots-j.XXXXXX")" || { echo "FAIL - could not create slots-j scratch dir" >&2; exit 1; }
: > "$W/err.log"
j_out="$(run_pf "$slots_j" "$p0" CADENCE_USAGE_LAUNCH=1 CADENCE_USAGE_WORKER=.hidden-worker HIMMEL_FLEET_CAP=4)"
check "(j) dot-prefixed CADENCE_USAGE_WORKER, 0 live, cap 4 -> PROCEED (rejected, not reserved)" PROCEED "$j_out"
if [ -e "$slots_j/.hidden-worker" ]; then
  FAIL=$((FAIL+1)); echo "FAIL - (j) a dot-prefixed reservation dir should never exist on disk"
else
  PASS=$((PASS+1)); echo "ok - (j) no reservation directory left behind for the dot-prefixed name"
fi
# a dot-prefixed name is likewise
# reserved under its bounded hash now, rather than proceeding uncounted.
j_hashkey="$(printf '%s' .hidden-worker | cksum | awk '{print $1}')"
if [ -f "$slots_j/$j_hashkey/expires" ]; then
  PASS=$((PASS+1)); echo "ok - (j) reserves under a bounded hashed key instead of proceeding uncounted"
else
  FAIL=$((FAIL+1)); echo "FAIL - (j) no hashed-key reservation created for the dot-prefixed name"
fi

# --- (k) CodeRabbit (PR #858, outside-diff): the `pid` write is what
# arm-resume.sh's release verifies ownership against, so a reservation whose
# pid write failed can never be released by its owner and lingers to its TTL
# (the failure shape). It is now gated like `expires`: refuse and
# clean up. The failure is injected with an exported `printf` function that
# fails only for the caller-pid line (the redirect still opens the file; the
# function's status is what the `&&` chain reads) and defers to the builtin
# for every other call.
slots_k="$(mktemp -d "$W/slots-k.XXXXXX")" || { echo "FAIL - could not create slots-k scratch dir" >&2; exit 1; }
: > "$W/err.log"
k_out="$(
  # shellcheck disable=SC2317,SC2329,SC2059  # exported into the run_pf bash; shadows the builtin only inside this subshell. No apostrophe here: bash 3.2 reads one inside a $( ) comment as an open quote.
  printf() { if [ "${1:-}" = '%s\n' ] && [ "${2:-}" = 424242 ]; then return 1; fi; builtin printf "$@"; }
  export -f printf
  run_pf "$slots_k" "$p0" CADENCE_USAGE_LAUNCH=1 CADENCE_USAGE_WORKER=HIMMEL-t9020-pidwritefail HIMMEL_FLEET_CAP=4 CADENCE_USAGE_CALLER_PID=424242
)"
check "(k) a failed pid write is a reservation failure -> SKIPPED-FLEET, not PROCEED" SKIPPED-FLEET "$k_out"
if [ -e "$slots_k/HIMMEL-t9020-pidwritefail" ]; then
  FAIL=$((FAIL+1)); echo "FAIL - (k) a reservation with no pid was left behind (unreleasable until TTL)"
else
  PASS=$((PASS+1)); echo "ok - (k) no half-written reservation left behind"
fi
# Control: the SAME injection with a different caller pid must not trip the
# shim, so the case above fails for the pid write and not for the harness.
slots_k2="$(mktemp -d "$W/slots-k2.XXXXXX")" || { echo "FAIL - could not create slots-k2 scratch dir" >&2; exit 1; }
k2_out="$(
  # shellcheck disable=SC2317,SC2329,SC2059  # exported into the run_pf bash; shadows the builtin only inside this subshell (no apostrophe in a $( ) comment, bash 3.2)
  printf() { if [ "${1:-}" = '%s\n' ] && [ "${2:-}" = 424242 ]; then return 1; fi; builtin printf "$@"; }
  export -f printf
  run_pf "$slots_k2" "$p0" CADENCE_USAGE_LAUNCH=1 CADENCE_USAGE_WORKER=HIMMEL-t9020-pidwriteok HIMMEL_FLEET_CAP=4 CADENCE_USAGE_CALLER_PID=424243
)"
check "(k) control: a different caller pid, same shim -> PROCEED" PROCEED "$k2_out"

# --- (l) a live session CONSUMES its reservation by NAME, but the
# reservation's directory name is not always the name the census sees — a name
# with a space (the census reads the first whitespace token of `-n`) and a
# name that cannot be one directory component ('/' or over NAME_MAX, so the
# key is a hash) never matched, and the slot was counted twice until the TTL.
# The reservation now also records the raw worker name in `name` and the consume
# check matches the live name against it too — but ONLY for a name with no
# whitespace, where the census's first token IS the whole name (exact identity).
# A name WITH whitespace is deliberately not consumed (see (l1)): the census
# cannot tell it from another worker sharing its first token.
count_resv() { local n=0 d; for d in "$1"/*/; do [ -d "$d" ] && n=$((n+1)); done; echo "$n"; }
# reserve_then_live <case> <worker> <live -n value> [counted]: reserve <worker> with
# no live session, then an informational read with one live `claude -n <live>`.
# Default: the live session must CONSUME the reservation. With `counted`: it
# must NOT — the reservation stays on disk and is counted alongside the live one.
reserve_then_live() {
  local label="$1" worker="$2" live="$3" mode="${4:-consumed}" slots pl out
  slots="$(mktemp -d "$W/slots-l.XXXXXX")" || { echo "FAIL - could not create slots-l scratch dir" >&2; exit 1; }
  out="$(run_pf "$slots" "$p0" CADENCE_USAGE_LAUNCH=1 CADENCE_USAGE_WORKER="$worker" HIMMEL_FLEET_CAP=4)"
  check "($label) setup: declared launch -> PROCEED, reservation created" PROCEED "$out"
  check "($label) reservation records the raw worker name" "$worker" "$(cat "$slots"/*/name 2>/dev/null)"
  pl="$(mktemp -d "$W/ps-l.XXXXXX")"; mk_ps_stub "$pl" "9001:claude:--model claude-opus-5 -n $live load doc"
  : > "$W/err.log"
  run_pf "$slots" "$pl" HIMMEL_FLEET_CAP=4 >/dev/null
  if [ "$mode" = counted ]; then
    if grep -q 'FLEET native=1 claudex=0 openrouter=0 reserved=1 total=2/4' "$W/err.log" 2>/dev/null; then
      PASS=$((PASS+1)); echo "ok - ($label) whitespace-name reservation NOT consumed by a first-token match (reserved=1, over-counts to the TTL)"
    else
      FAIL=$((FAIL+1)); echo "FAIL - ($label) whitespace-name reservation was consumed by a first-token match"; grep 'FLEET ' "$W/err.log" || true
    fi
    check "($label) unconsumed reservation directory stays on disk" 1 "$(count_resv "$slots")"
    return 0
  fi
  if grep -q 'FLEET native=1 claudex=0 openrouter=0 reserved=0 total=1/4' "$W/err.log" 2>/dev/null; then
    PASS=$((PASS+1)); echo "ok - ($label) live session consumes the reservation (reserved=0, not double-counted)"
  else
    FAIL=$((FAIL+1)); echo "FAIL - ($label) reservation not consumed by the matching live session"; grep 'FLEET ' "$W/err.log" || true
  fi
  check "($label) consumed reservation directory removed from disk" 0 "$(count_resv "$slots")"
}
# A name with whitespace is a documented over-count, not a fix: the census only
# exposes the first token, which two different workers can share.
reserve_then_live "l1 space in name (documented over-count)" "HIMMEL-t9500-foo bar" "HIMMEL-t9500-foo bar" counted
reserve_then_live "l2 slash in name (hashed key)" "HIMMEL-t9501/x" "HIMMEL-t9501/x"
l3_long="HIMMEL-t9502-$(printf 'x%.0s' $(seq 1 300))"
reserve_then_live "l3 over NAME_MAX (hashed key)" "$l3_long" "$l3_long"
# Control: the plain same-name shape (b) still consumes — it must stay green.
reserve_then_live "l0 control same name" "HIMMEL-t9503-plain" "HIMMEL-t9503-plain"

# --- (m) a reservation written by the OLD code has no `name` file, and workers
# launched from older worktrees share $SLOTS — it must still be consumed by
# the directory-name match.
slots_m="$(mktemp -d "$W/slots-m.XXXXXX")" || { echo "FAIL - could not create slots-m scratch dir" >&2; exit 1; }
mkdir -p "$slots_m/HIMMEL-t9504-oldcode"
printf '%s\n' "$((NOW + 600))" > "$slots_m/HIMMEL-t9504-oldcode/expires"
printf '%s\n' "$$" > "$slots_m/HIMMEL-t9504-oldcode/pid"
pm="$W/ps-m"; mk_ps_stub "$pm" '9001:claude:--model claude-opus-5 -n HIMMEL-t9504-oldcode load doc'
: > "$W/err.log"
run_pf "$slots_m" "$pm" HIMMEL_FLEET_CAP=4 >/dev/null
if grep -q 'FLEET native=1 claudex=0 openrouter=0 reserved=0 total=1/4' "$W/err.log" 2>/dev/null; then
  PASS=$((PASS+1)); echo "ok - (m) a name-file-less (old-code) reservation is still consumed by the dir-name match"
else
  FAIL=$((FAIL+1)); echo "FAIL - (m) old-code reservation not consumed"; grep 'FLEET ' "$W/err.log" || true
fi
check "(m) consumed old-code reservation removed from disk" 0 "$(count_resv "$slots_m")"

# --- (n) the `name` file changes nothing about pruning or the census glob: a
# STALE reservation that has one is still pruned (and not counted), and a live
# reservation that has one and matches no live session still counts once.
slots_n="$(mktemp -d "$W/slots-n.XXXXXX")" || { echo "FAIL - could not create slots-n scratch dir" >&2; exit 1; }
mkdir -p "$slots_n/HIMMEL-t9505-stale" "$slots_n/HIMMEL-t9506-fresh"
printf '%s\n' "$((NOW - 10))" > "$slots_n/HIMMEL-t9505-stale/expires"; printf '%s\n' "$$" > "$slots_n/HIMMEL-t9505-stale/pid"
printf '%s\n' "HIMMEL-t9505-stale" > "$slots_n/HIMMEL-t9505-stale/name"
printf '%s\n' "$((NOW + 600))" > "$slots_n/HIMMEL-t9506-fresh/expires"; printf '%s\n' "$$" > "$slots_n/HIMMEL-t9506-fresh/pid"
printf '%s\n' "HIMMEL-t9506-fresh" > "$slots_n/HIMMEL-t9506-fresh/name"
: > "$W/err.log"
run_pf "$slots_n" "$p0" HIMMEL_FLEET_CAP=4 >/dev/null
if grep -q 'FLEET native=0 claudex=0 openrouter=0 reserved=1 total=1/4' "$W/err.log" 2>/dev/null; then
  PASS=$((PASS+1)); echo "ok - (n) stale reservation with a name file pruned, unmatched live one counted once"
else
  FAIL=$((FAIL+1)); echo "FAIL - (n) prune/count changed by the name file"; grep 'FLEET ' "$W/err.log" || true
fi
if [ -e "$slots_n/HIMMEL-t9505-stale" ]; then
  FAIL=$((FAIL+1)); echo "FAIL - (n) stale reservation with a name file was not removed from disk"
else
  PASS=$((PASS+1)); echo "ok - (n) stale reservation with a name file removed from disk"
fi
check "(n) unmatched unexpired reservation with a name file stays on disk" 1 "$(count_resv "$slots_n")"

# --- (o) a first token carried by TWO pending reservations is ambiguous: one
# live `-n shared-name` names neither "shared-name a" nor "... b",
# so it consumes NEITHER — whitespace names are never consumed by the name-file
# match; the census may over-count but must never under-count. Stateless, so it
# must hold on every later preflight too (a consume-one-per-run rule eats the
# sibling on the second run). Regression for the panel's first-token class.
slots_o="$(mktemp -d "$W/slots-o.XXXXXX")" || { echo "FAIL - could not create slots-o scratch dir" >&2; exit 1; }
for sfx in a b; do
  mkdir -p "$slots_o/HIMMEL-t9507-shared_$sfx"
  printf '%s\n' "$((NOW + 600))" > "$slots_o/HIMMEL-t9507-shared_$sfx/expires"
  printf '%s\n' "$$" > "$slots_o/HIMMEL-t9507-shared_$sfx/pid"
  printf '%s\n' "HIMMEL-t9507-shared $sfx" > "$slots_o/HIMMEL-t9507-shared_$sfx/name"
done
po="$W/ps-o"; mk_ps_stub "$po" '9001:claude:--model claude-opus-5 -n HIMMEL-t9507-shared load doc'
for o_run in first second; do
  : > "$W/err.log"
  run_pf "$slots_o" "$po" HIMMEL_FLEET_CAP=4 >/dev/null
  if grep -q 'FLEET native=1 claudex=0 openrouter=0 reserved=2 total=3/4' "$W/err.log" 2>/dev/null; then
    PASS=$((PASS+1)); echo "ok - (o) $o_run preflight: ambiguous first token consumes neither reservation (reserved=2, total=3)"
  else
    FAIL=$((FAIL+1)); echo "FAIL - (o) $o_run preflight: an ambiguous first token consumed a reservation"; grep 'FLEET ' "$W/err.log" || true
  fi
  check "(o) $o_run preflight: both same-first-token reservations stay on disk" 2 "$(count_resv "$slots_o")"
done

# --- (p) the census used to expose only the FIRST whitespace token
# of a live `-n` value, so a reservation keyed on that token was consumed by a
# DIFFERENT live worker sharing it. Where /proc/<pid>/cmdline is readable the census
# now reads the exact argv element after `-n`, and consumption compares the FULL
# name. mk_argv_stub writes BOTH views a real box has: the ps line (argv joined
# by spaces, control characters shown as `?` like ps does) and the NUL-separated
# cmdline. The suites above build ps-only stubs (no cmdline file) — that is the
# fallback path (no procfs), still first-token, and stays covered by (b)/(l)/(m)/(o).
mk_argv_stub() { # <dir> <pid> <ps-visible -n value> <exact -n value>
  local dir="$1" pid="$2" shown="$3" exact="$4"
  mkdir -p "$dir/proc/$pid"
  printf '%s' claude > "$dir/proc/$pid/comm"
  printf '%s %s\n' "$pid" "--model claude-opus-5 -n $shown load doc" > "$dir/ps.data"
  printf '%s\0' claude --model claude-opus-5 -n "$exact" load doc > "$dir/proc/$pid/cmdline"
  printf '%s\n' '#!/usr/bin/env bash' "cat '$dir/ps.data'" > "$dir/ps"
  chmod +x "$dir/ps"
}
# p_live <slots> <ps-visible> <exact>: informational read with one live session.
p_live() {
  local pp
  pp="$(mktemp -d "$W/ps-p.XXXXXX")" || { echo "FAIL - could not create ps-p scratch dir" >&2; exit 1; }
  mk_argv_stub "$pp" 9001 "$2" "$3"
  : > "$W/err.log"
  run_pf "$1" "$pp" HIMMEL_FLEET_CAP=4 >/dev/null
}
p_expect() { # <label> <slots> consumed|kept
  if [ "$3" = kept ]; then
    if grep -q 'FLEET native=1 claudex=0 openrouter=0 reserved=1 total=2/4' "$W/err.log" 2>/dev/null; then
      PASS=$((PASS+1)); echo "ok - ($1) not consumed by a different live full name (reserved=1)"
    else
      FAIL=$((FAIL+1)); echo "FAIL - ($1) reservation consumed by a live session with a different full name"; grep 'FLEET ' "$W/err.log" || true
    fi
    check "($1) unconsumed reservation stays on disk" 1 "$(count_resv "$2")"
  else
    if grep -q 'FLEET native=1 claudex=0 openrouter=0 reserved=0 total=1/4' "$W/err.log" 2>/dev/null; then
      PASS=$((PASS+1)); echo "ok - ($1) consumed by the live session with the identical full name (reserved=0)"
    else
      FAIL=$((FAIL+1)); echo "FAIL - ($1) not consumed by the identical live full name"; grep 'FLEET ' "$W/err.log" || true
    fi
    check "($1) consumed reservation removed from disk" 0 "$(count_resv "$2")"
  fi
}
# p_case <label> <worker> <ps-visible live> <exact live> consumed|kept
p_case() {
  local slots out
  slots="$(mktemp -d "$W/slots-p.XXXXXX")" || { echo "FAIL - could not create slots-p scratch dir" >&2; exit 1; }
  out="$(run_pf "$slots" "$p0" CADENCE_USAGE_LAUNCH=1 CADENCE_USAGE_WORKER="$2" HIMMEL_FLEET_CAP=4)"
  check "($1) setup: declared launch -> PROCEED, reservation created" PROCEED "$out"
  p_live "$slots" "$3" "$4"
  p_expect "$1" "$slots" "$5"
}
# p1: the plain-name shape the ticket names (pre-#920 too): a live
# `-n "NAME anything"` shares the first token with a NAME reservation.
p_case "p1 plain reservation, live shares the first token" "HIMMEL-t9600" "HIMMEL-t9600 anything" "HIMMEL-t9600 anything" kept
# p2: a hashed-key (slash) name, live `-n "<name> other"`.
p_case "p2 slash reservation, live shares the first token" "HIMMEL-t9601/x" "HIMMEL-t9601/x other" "HIMMEL-t9601/x other" kept
# p3: a whitespace name is now exact — consumed by the identical full name.
p_case "p3 whitespace reservation, identical live full name" "HIMMEL-t9602-foo bar" "HIMMEL-t9602-foo bar" "HIMMEL-t9602-foo bar" consumed
# p4 control: the plain same-name shape still consumes with a cmdline present.
p_case "p4 control same name, cmdline present" "HIMMEL-t9603-plain" "HIMMEL-t9603-plain" "HIMMEL-t9603-plain" consumed
# p5 guards: a live name with a control character is never a list entry, so it
# can neither be stripped down to a plain name (a trailing newline lost to `$(...)`)
# nor forge a second line that consumes another worker's reservation.
p5a_nl=$'\n'
p_case "p5a live name with a trailing newline" "HIMMEL-t9604-x" "HIMMEL-t9604-x?" "HIMMEL-t9604-x$p5a_nl" kept
p5b_exact="$(printf 'HIMMEL-t9605-a\nHIMMEL-t9606-b')"
p_case "p5b live name embedding a second line" "HIMMEL-t9606-b" "HIMMEL-t9605-a?HIMMEL-t9606-b" "$p5b_exact" kept

# p6: a reservation name with a newline or any control character is refused at
# reserve time — the name file is read as one line, so it could otherwise forge
# an identity ("foo/bar<LF>other" read as "foo/bar").
for p6 in "$(printf 'HIMMEL-t9607/x\nother')" "$(printf 'HIMMEL-t9608\tx')" "$(printf 'HIMMEL-t9609\rx')"; do
  slots_p6="$(mktemp -d "$W/slots-p6.XXXXXX")" || { echo "FAIL - could not create slots-p6 scratch dir" >&2; exit 1; }
  : > "$W/ledger.jsonl"
  p6_out="$(run_pf "$slots_p6" "$p0" CADENCE_USAGE_LAUNCH=1 CADENCE_USAGE_WORKER="$p6" HIMMEL_FLEET_CAP=4)"
  check "(p6) a control character in the worker name -> SKIPPED-FLEET, not PROCEED" SKIPPED-FLEET "$p6_out"
  check "(p6) no reservation left behind for a control-character name" 0 "$(count_resv "$slots_p6")"
  # The refusal is recorded in the JSONL ledger: the rejected name must not split
  # the record (newline) or put a raw control character inside the JSON string.
  check "(p6) the ledger gets exactly one record for the refused name" 1 "$(grep -c '' "$W/ledger.jsonl")"
  check "(p6) the ledger record carries no raw control character" 0 "$(tr -d '\n' < "$W/ledger.jsonl" | tr -cd '[:cntrl:]' | wc -c | tr -d ' ')"
done
# p6b: same class, no control character — a quote or backslash in the worker name
# must be escaped in the ledger record, not close the JSON string early.
slots_p6b="$(mktemp -d "$W/slots-p6b.XXXXXX")" || { echo "FAIL - could not create slots-p6b scratch dir" >&2; exit 1; }
: > "$W/ledger.jsonl"
run_pf "$slots_p6b" "$p0" CADENCE_USAGE_LAUNCH=1 CADENCE_USAGE_WORKER='HIMMEL-t9611"x\y' HIMMEL_FLEET_CAP=4 >/dev/null
check "(p6b) a quote/backslash in the worker name is escaped in the ledger record" 1 "$(grep -cF 'HIMMEL-t9611\"x\\y' "$W/ledger.jsonl")"
# p7: a PRE-EXISTING (forged / older-copy) name file whose second line differs
# is not read as its first line: it must not consume the live `NAME/x`.
slots_p7="$(mktemp -d "$W/slots-p7.XXXXXX")" || { echo "FAIL - could not create slots-p7 scratch dir" >&2; exit 1; }
mkdir -p "$slots_p7/4242"
printf '%s\n' "$((NOW + 600))" > "$slots_p7/4242/expires"; printf '%s\n' "$$" > "$slots_p7/4242/pid"
printf '%s\n%s\n' "HIMMEL-t9610/x" "other" > "$slots_p7/4242/name"
p_live "$slots_p7" "HIMMEL-t9610/x" "HIMMEL-t9610/x"
p_expect "p7 multi-line name file" "$slots_p7" kept
# p7b: extra trailing blank lines in a name file must not be normalised away
# ($(cat) strips ALL trailing newlines): only the single LF the writer emits is
# part of the file format, anything more is a multi-line identity.
slots_p7b="$(mktemp -d "$W/slots-p7b.XXXXXX")" || { echo "FAIL - could not create slots-p7b scratch dir" >&2; exit 1; }
mkdir -p "$slots_p7b/4243"
printf '%s\n' "$((NOW + 600))" > "$slots_p7b/4243/expires"; printf '%s\n' "$$" > "$slots_p7b/4243/pid"
printf '%s\n\n' "HIMMEL-t9611-x" > "$slots_p7b/4243/name"
p_live "$slots_p7b" "HIMMEL-t9611-x" "HIMMEL-t9611-x"
p_expect "p7b name file with extra trailing blank lines" "$slots_p7b" kept
# p7c: a NUL byte in a name file is not a complete identity — `read -d ''`
# stops at it, so the prefix must not be accepted as the whole name.
slots_p7c="$(mktemp -d "$W/slots-p7c.XXXXXX")" || { echo "FAIL - could not create slots-p7c scratch dir" >&2; exit 1; }
mkdir -p "$slots_p7c/4244"
printf '%s\n' "$((NOW + 600))" > "$slots_p7c/4244/expires"; printf '%s\n' "$$" > "$slots_p7c/4244/pid"
printf 'HIMMEL-t9612-x\0other\n' > "$slots_p7c/4244/name"
p_live "$slots_p7c" "HIMMEL-t9612-x" "HIMMEL-t9612-x"
p_expect "p7c name file with an embedded NUL" "$slots_p7c" kept
# p8: the reservation DIRECTORY name is an identity too. `$(basename)` strips a
# trailing newline ("NAME-x<LF>" -> "NAME-x") and a multi-line
# name handed to `grep -F` is a LIST of patterns, so either shape would consume
# a plain live name. A control-character directory name matches nothing.
p8_i=0
for p8 in $'HIMMEL-t9613-x\n' $'HIMMEL-t9614-y\nHIMMEL-t9615-z'; do
  p8_i=$((p8_i + 1))
  slots_p8="$(mktemp -d "$W/slots-p8.XXXXXX")" || { echo "FAIL - could not create slots-p8 scratch dir" >&2; exit 1; }
  mkdir -p "$slots_p8/$p8"
  printf '%s\n' "$((NOW + 600))" > "$slots_p8/$p8/expires"; printf '%s\n' "$$" > "$slots_p8/$p8/pid"
  case $p8_i in
    1) p_live "$slots_p8" "HIMMEL-t9613-x" "HIMMEL-t9613-x" ;;
    2) p_live "$slots_p8" "HIMMEL-t9615-z" "HIMMEL-t9615-z" ;;
  esac
  p_expect "p8.$p8_i reservation directory name with a newline" "$slots_p8" kept
done

# --- (q) a worker that has WRAPPED (queue lock released, last
# status bullet WRAPPED) but whose process is still alive no longer counts
# against FLEET_CAP. mk_wrapped_stub builds the cmdline shape
# worker-claude-launcher.sh always uses (`load <DOC> and continue` as ONE argv
# element after `-n <name>`) so fleet_doc_for_pid resolves the doc without a
# glob. The lock check (fleet-wrapped.sh's fleet_lock_dir_for_doc) reads the
# on-disk lock dir directly — no queue-lock.sh exec, per the
# redesign that keeps this out of scripts/cr's guarded reachability closure
# — so ql_lockdir_stub builds/omits that dir itself, at the same path
# fleet_lock_dir_for_doc computes for a doc under
# FLEET_HANDOVER_ROOT_OVERRIDE (see the (r) drift guard below for a fixture
# that drives the REAL queue-lock.sh instead of building this by hand).
# RED first (pre-fix): every case below reports native=1 — the unfixed
# census has no notion of WRAPPED at all.
mk_wrapped_stub() { # <dir> <pid> <name> <doc>
  local dir="$1" pid="$2" name="$3" doc="$4"
  mkdir -p "$dir/proc/$pid"
  printf '%s' claude > "$dir/proc/$pid/comm"
  printf '%s %s\n' "$pid" "--model claude-opus-5 -n $name load doc" > "$dir/ps.data"
  printf '%s\n' '#!/usr/bin/env bash' "cat '$dir/ps.data'" > "$dir/ps"
  chmod +x "$dir/ps"
  printf 'claude\0--model\0claude-opus-5\0-n\0%s\0load %s and continue\0' "$name" "$doc" > "$dir/proc/$pid/cmdline"
}
ql_lockdir_stub() { # <root> <doc> free|held -- builds/omits the on-disk
  # lock dir fleet_lock_dir_for_doc (and queue-lock.sh itself) would compute
  # for <doc> under <root> -- slug = <doc>'s basename minus ".md" (these
  # fixtures never nest doc under a subdirectory of root, so no "/" fold).
  local root="$1" doc="$2" state="$3" slug lockdir
  slug="$(basename "$doc" .md)"
  lockdir="$root/.locks/queue/$slug.lock"
  case "$state" in
    free) rm -rf "$lockdir" ;;
    held) mkdir -p "$lockdir"; printf '{"session":"stub"}\n' > "$lockdir/owner.json" ;;
  esac
}
q_run() { # <label> <doc-body> <lock-state> <expect: 0|1 native count>
  local label="$1" body="$2" lock="$3" expect="$4"
  local qdir="$W/q-$label"; mkdir -p "$qdir"
  local doc="$qdir/doc.md"
  printf '%s\n' "$body" > "$doc"
  ql_lockdir_stub "$qdir" "$doc" "$lock"
  local pdir="$W/q-$label-ps"
  mk_wrapped_stub "$pdir" 9701 "HIMMEL-t9701-wrapped" "$doc"
  local slots; slots="$(mktemp -d "$W/q-$label-slots.XXXXXX")" || { echo "FAIL - could not create q-$label slots dir" >&2; exit 1; }
  : > "$W/err.log"
  run_pf "$slots" "$pdir" HIMMEL_FLEET_CAP=4 FLEET_HANDOVER_ROOT_OVERRIDE="$qdir" >/dev/null
  check "(q.$label) fleet_native" "$expect" "$(grep -oE 'native=[0-9]+' "$W/err.log" | head -1 | cut -d= -f2)"
}
q_run wrapped-free "## Results
- 10:00 WRAPPED — done." free 0
q_run held-not-wrapped "## Results
- 10:00 WRAPPED — done." held 1
q_run free-not-wrapped "## Results
- 10:00 READY — holding for GO." free 1
q_run no-status-bullet "## Results
- 10:00 some note with no marker." free 1
q_run wrapped-example-above-results "- 10:00 WRAPPED — example bullet in prose, before the real Results section.
## Results
- 10:00 READY — holding for GO." free 1

# --- (r) drift guard: drives the REAL scripts/handover/
# queue-lock.sh (not a stub) to genuinely acquire and release a lock on a
# real doc, and asserts fleet-wrapped.sh's pure-bash fleet_lock_dir_for_doc
# agrees with it at every step, via the SAME root resolution (HANDOVER_DIR)
# both sides read — a straight stub can't catch queue-lock.sh's on-disk
# format (lock dir path, slug algorithm) drifting away from this reader's
# copy of it; this fixture can.
r_dir="$W/r-drift"; mkdir -p "$r_dir"
r_doc="$r_dir/doc.md"
printf '%s\n' "- 10:00 LIVE — working." > "$r_doc"
( . "$REPO/scripts/lib/fleet-wrapped.sh"; HANDOVER_DIR="$r_dir" fleet_lock_dir_for_doc "$r_doc" ) > "$W/r-lockdir.txt" 2>/dev/null
r_lockdir="$(cat "$W/r-lockdir.txt")"
check "(r) fleet_lock_dir_for_doc resolved a lockdir" 1 "$([ -n "$r_lockdir" ] && echo 1 || echo 0)"
check "(r) lock dir absent before acquire" absent "$([ -e "$r_lockdir" ] && echo present || echo absent)"
r_ql_out="$(HANDOVER_DIR="$r_dir" bash "$REPO/scripts/handover/queue-lock.sh" acquire "$r_doc" 2>&1)"
r_token="$(printf '%s\n' "$r_ql_out" | sed -n "s/.*release-token: \`\([^\`]*\)\`.*/\1/p")"
check "(r) real queue-lock acquire printed a token" 1 "$([ -n "$r_token" ] && echo 1 || echo 0)"
check "(r) lock dir present after real acquire" present "$([ -e "$r_lockdir" ] && echo present || echo absent)"
HANDOVER_DIR="$r_dir" bash "$REPO/scripts/handover/queue-lock.sh" release "$r_doc" "$r_token" >/dev/null 2>&1
check "(r) lock dir absent after real release" absent "$([ -e "$r_lockdir" ] && echo present || echo absent)"

# --- (s)/(t)/(u) a LIVE holder that stays blocked: below the hard ceiling
# (FLEET_ADMIT_MAX_HOLD_SECS) it is never reclaimed and the refusal names it
# (pid, age, command); past the ceiling it is reclaimed and the reclaim logs
# pid and age. The holder is a `sleep` (deterministic, no CPU load).
sleep 120 & s_holder=$!
slots_s="$(mktemp -d "$W/slots-s.XXXXXX")" || { echo "FAIL - could not create slots-s scratch dir" >&2; exit 1; }
mkdir -p "$slots_s/.admit"
printf '%s\n' "$((NOW - 150))" > "$slots_s/.admit/acquired"
printf '%s\n' "$s_holder" > "$slots_s/.admit/pid"
: > "$W/err.log"
s_out="$(run_pf "$slots_s" "$p0" CADENCE_USAGE_LAUNCH=1 CADENCE_USAGE_WORKER=HIMMEL-t9020-below HIMMEL_FLEET_CAP=4 FLEET_ADMIT_LAUNCH_WAIT_SECS=0 FLEET_ADMIT_MAX_HOLD_SECS=600 FLEET_ADMIT_RETRY_ITERS=3 FLEET_ADMIT_RETRY_SLEEP=0.01)"
check "(s) live holder 150s old, ceiling 600s -> not reclaimed, SKIPPED-FLEET" SKIPPED-FLEET "$s_out"
if grep -q "holder pid $s_holder .*age 1[0-9][0-9]s, command: sleep" "$W/err.log"; then
  PASS=$((PASS+1)); echo "ok - (t) the refusal names the live holder (pid, age, command name)"
else
  FAIL=$((FAIL+1)); echo "FAIL - (t) refusal does not name the live holder"; tail -3 "$W/err.log"
fi
: > "$W/err.log"
u_out="$(run_pf "$slots_s" "$p0" CADENCE_USAGE_LAUNCH=1 CADENCE_USAGE_WORKER=HIMMEL-t9021-past HIMMEL_FLEET_CAP=4 FLEET_ADMIT_LAUNCH_WAIT_SECS=0 FLEET_ADMIT_MAX_HOLD_SECS=100 FLEET_ADMIT_RETRY_ITERS=3 FLEET_ADMIT_RETRY_SLEEP=0.01)"
check "(u) live holder 150s old, ceiling 100s -> reclaimed, PROCEED" PROCEED "$u_out"
if grep -q "reclaiming .*holder pid $s_holder .*age 1[0-9][0-9]s" "$W/err.log"; then
  PASS=$((PASS+1)); echo "ok - (u) the reclaim logs the holder pid and age"
else
  FAIL=$((FAIL+1)); echo "FAIL - (u) reclaim did not log pid and age"; tail -3 "$W/err.log"
fi
kill "$s_holder" 2>/dev/null; wait "$s_holder" 2>/dev/null

# --- (v) a reclaim that lands mid-section: the census stub rewrites
# .admit/pid the way a reclaimer's fresh claim would, so the resumed holder
# must refuse instead of deciding on a stale census.
slots_v="$(mktemp -d "$W/slots-v.XXXXXX")" || { echo "FAIL - could not create slots-v scratch dir" >&2; exit 1; }
p_steal="$W/ps-steal"; mk_ps_stub "$p_steal"
printf '%s\n' '#!/usr/bin/env bash' "[ -f '$slots_v/.admit/pid' ] && printf '%s\n' 1 > '$slots_v/.admit/pid'" "cat '$p_steal/ps.data'" > "$p_steal/ps"
: > "$W/err.log"
v_out="$(run_pf "$slots_v" "$p_steal" CADENCE_USAGE_LAUNCH=1 CADENCE_USAGE_WORKER=HIMMEL-t9022-stolen HIMMEL_FLEET_CAP=4 FLEET_ADMIT_LAUNCH_WAIT_SECS=0)"
check "(v) lock reclaimed mid-section -> resumed holder refuses, SKIPPED-FLEET" SKIPPED-FLEET "$v_out"
if grep -q "was reclaimed while this preflight held it" "$W/err.log"; then
  PASS=$((PASS+1)); echo "ok - (v) the refusal says the lock was reclaimed"
else
  FAIL=$((FAIL+1)); echo "FAIL - (v) no reclaimed-lock message"; tail -3 "$W/err.log"
fi
check "(v) no reservation was created by the displaced holder" 0 "$(find "$slots_v" -mindepth 1 -maxdepth 1 -type d ! -name '.*' | wc -l | tr -d ' ')"

# --- (w) the ceiling boundary: age == ceiling reclaims, ceiling-1 does not.
sleep 120 & w_holder=$!
slots_w="$(mktemp -d "$W/slots-w.XXXXXX")" || { echo "FAIL - could not create slots-w scratch dir" >&2; exit 1; }
mkdir -p "$slots_w/.admit"
printf '%s\n' "$w_holder" > "$slots_w/.admit/pid"
printf '%s\n' "$(( $(date +%s) - 97 ))" > "$slots_w/.admit/acquired"
w_below="$(run_pf "$slots_w" "$p0" CADENCE_USAGE_LAUNCH=1 CADENCE_USAGE_WORKER=HIMMEL-t9023-below HIMMEL_FLEET_CAP=4 FLEET_ADMIT_LAUNCH_WAIT_SECS=0 FLEET_ADMIT_MAX_HOLD_SECS=100 FLEET_ADMIT_RETRY_ITERS=3 FLEET_ADMIT_RETRY_SLEEP=0.01)"
check "(w) age just under the ceiling -> not reclaimed" SKIPPED-FLEET "$w_below"
printf '%s\n' "$(( $(date +%s) - 100 ))" > "$slots_w/.admit/acquired"
w_at="$(run_pf "$slots_w" "$p0" CADENCE_USAGE_LAUNCH=1 CADENCE_USAGE_WORKER=HIMMEL-t9024-at HIMMEL_FLEET_CAP=4 FLEET_ADMIT_LAUNCH_WAIT_SECS=0 FLEET_ADMIT_MAX_HOLD_SECS=100 FLEET_ADMIT_RETRY_ITERS=3 FLEET_ADMIT_RETRY_SLEEP=0.01)"
check "(w) age at the ceiling -> reclaimed" PROCEED "$w_at"

# --- (x) the default ceiling is 10 x FLEET_ADMIT_STALE_SECS, read base 10
# (a zero-padded "08" must not be octal): ceiling 80s.
rm -rf "$slots_w/.admit"; mkdir -p "$slots_w/.admit"
printf '%s\n' "$w_holder" > "$slots_w/.admit/pid"
printf '%s\n' "$(( $(date +%s) - 70 ))" > "$slots_w/.admit/acquired"
x_below="$(run_pf "$slots_w" "$p0" CADENCE_USAGE_LAUNCH=1 CADENCE_USAGE_WORKER=HIMMEL-t9025-xlow HIMMEL_FLEET_CAP=4 FLEET_ADMIT_LAUNCH_WAIT_SECS=0 FLEET_ADMIT_STALE_SECS=08 FLEET_ADMIT_RETRY_ITERS=3 FLEET_ADMIT_RETRY_SLEEP=0.01)"
check "(x) default ceiling 10 x 08s: 70s old -> not reclaimed" SKIPPED-FLEET "$x_below"
printf '%s\n' "$(( $(date +%s) - 90 ))" > "$slots_w/.admit/acquired"
x_past="$(run_pf "$slots_w" "$p0" CADENCE_USAGE_LAUNCH=1 CADENCE_USAGE_WORKER=HIMMEL-t9026-xhigh HIMMEL_FLEET_CAP=4 FLEET_ADMIT_LAUNCH_WAIT_SECS=0 FLEET_ADMIT_STALE_SECS=08 FLEET_ADMIT_RETRY_ITERS=3 FLEET_ADMIT_RETRY_SLEEP=0.01)"
check "(x) default ceiling 10 x 08s: 90s old -> reclaimed" PROCEED "$x_past"
kill "$w_holder" 2>/dev/null; wait "$w_holder" 2>/dev/null

# --- (y) FLEET_ADMIT_BROKEN_RM_SECS bounds the gate-debris sweep: an rm that
# hangs on the debris is abandoned at the deadline, the take refuses, and the
# release logs that it left the lock to age out — within seconds, not the hang.
slots_y="$(mktemp -d "$W/slots-y.XXXXXX")" || { echo "FAIL - could not create slots-y scratch dir" >&2; exit 1; }
mkdir -p "$slots_y/.admit.reclaim.broken.hung" "$W/rmbin"
printf '%s\n' '#!/bin/sh' 'case "$*" in *broken*) sleep 8; exit 0 ;; esac' 'exec /bin/rm "$@"' > "$W/rmbin/rm"
chmod +x "$W/rmbin/rm"
: > "$W/err.log"
y_start="$(date +%s)"
y_out="$(run_pf "$slots_y" "$p0" PATH="$W/rmbin:$PATH" CADENCE_USAGE_LAUNCH=1 CADENCE_USAGE_WORKER=HIMMEL-t9027-rm HIMMEL_FLEET_CAP=4 FLEET_ADMIT_BROKEN_RM_SECS=1 FLEET_ADMIT_RELEASE_ITERS=2 FLEET_ADMIT_RETRY_SLEEP=0.01)"
y_secs=$(( $(date +%s) - y_start ))
check "(y) a hung debris sweep is abandoned at the deadline" 1 "$([ "$y_secs" -le 6 ] && echo 1 || echo 0)"
if grep -q "could not take the admit-lock gate" "$W/err.log"; then
  PASS=$((PASS+1)); echo "ok - (y) the release logs that the gate could not be taken"
else
  FAIL=$((FAIL+1)); echo "FAIL - (y) no gate-take failure logged"; tail -3 "$W/err.log"
fi
check "(y) the verdict is still emitted" PROCEED "$y_out"

SUT_LIB="$(cd "$(dirname "$SUT")" && pwd)"
SUT_ROOT="$(cd "$SUT_LIB/../.." && pwd)"
is_int() { case "$1" in ''|*[!0-9]*) return 1 ;; esac; }
err_has() {
  if grep -qF -- "$2" "$W/err.log"; then PASS=$((PASS+1)); echo "ok - $1"
  else FAIL=$((FAIL+1)); echo "FAIL - $1: no '$2' in stderr"; grep 'bank-preflight' "$W/err.log" | tail -5; fi
}
err_lacks() {
  if grep -qF -- "$2" "$W/err.log"; then FAIL=$((FAIL+1)); echo "FAIL - $1: '$2' in stderr"; grep -F -- "$2" "$W/err.log" | head -3
  else PASS=$((PASS+1)); echo "ok - $1"; fi
}
mk_loss_tree() {
  local tree="$1" where="$2" mode="$3" extra="${4:-:}" e
  mkdir -p "$tree/scripts/lib" "$tree/marks"
  for e in "$SUT_ROOT"/* "$SUT_ROOT"/.[!.]*; do
    [ -e "$e" ] || [ -L "$e" ] || continue
    [ "${e##*/}" = scripts ] || ln -s "$e" "$tree/${e##*/}"
  done
  for e in "$SUT_ROOT"/scripts/*; do
    [ "${e##*/}" = lib ] || ln -s "$e" "$tree/scripts/${e##*/}"
  done
  for e in "$SUT_LIB"/*; do
    case "${e##*/}" in
      chokepoint-seam-guard.sh|usage-preflight.sh|fleet_runtime.py) cp -p "$e" "$tree/scripts/lib/" ;;
      fleet-reservation-key.sh) ;;
      *) ln -s "$e" "$tree/scripts/lib/${e##*/}" ;;
    esac
  done
  {
    printf '. %q\n' "$SUT_LIB/fleet-reservation-key.sh"
    printf '_lt_marks=%q\n_lt_mode=%q\n' "$tree/marks" "$mode"
    cat <<'TRIGGER'
_lt_fire() {
  [ "$_lt_mode" = every ] || [ ! -e "$_lt_marks/fired" ] || return 0
  echo x >> "$_lt_marks/fired"
  rm -rf "$SLOTS/.admit"
  _lt_extra >/dev/null
}
TRIGGER
    printf '_lt_extra() {\n%s\n}\n' "$extra"
    case "$where" in
      top) printf '_lt_fire\n' ;;
      func) printf '%s\n' 'eval "_lt_real_$(declare -f fleet_reservation_key)"' \
              'fleet_reservation_key() { _lt_fire; _lt_real_fleet_reservation_key "$@"; }' ;;
    esac
  } > "$tree/scripts/lib/fleet-reservation-key.sh"
}
mk_ps_calls() {
  mkdir -p "$1/proc"; printf '0\n' > "$1/n"
  {
    printf '#!/usr/bin/env bash\n'
    printf 'n=$(( $(cat %q) + 1 )); printf "%%s\\n" "$n" > %q\n' "$1/n" "$1/n"
    printf 'if [ "$n" -eq 2 ]; then %s; fi\n' "$2"
    printf 'if [ "$n" -eq 3 ]; then %s; fi\n' "${3:-:}"
    printf 'exit 0\n'
  } > "$1/ps"
  chmod +x "$1/ps"
}

lt_r2="$W/lt-r2"; mk_loss_tree "$lt_r2" func once
slots_r2="$(mktemp -d "$W/slots-r2.XXXXXX")" || exit 1
: > "$W/err.log"
r2_out="$(SUT="$lt_r2/scripts/lib/usage-preflight.sh" run_pf "$slots_r2" "$p0" CADENCE_USAGE_LAUNCH=1 CADENCE_USAGE_WORKER=HIMMEL-t9800-r2 HIMMEL_FLEET_CAP=4)"
check "(R2) the loss trigger fired" 1 "$([ -e "$lt_r2/marks/fired" ] && echo 1 || echo 0)"
check "(R2) a lock lost after the last pid check, once -> admitted" PROCEED "$r2_out"
err_has "(R2) the post-reservation re-read re-runs the admission" 'admission lock lost (post-reserve) — re-running admission (1 of 2)'
check "(R2) one slot" 1 "$(count_resv "$slots_r2")"

sleep 120 & r2k_filler=$!
slots_r2k="$(mktemp -d "$W/slots-r2k.XXXXXX")" || exit 1
lt_r2k="$W/lt-r2k"
mk_loss_tree "$lt_r2k" func once "$(printf 'mkdir %q; printf "%%s\\n" %q > %q; printf "%%s\\n" %q > %q; printf "native\\n" > %q' \
  "$slots_r2k/HIMMEL-t9801-filler" "$((NOW + 900))" "$slots_r2k/HIMMEL-t9801-filler/expires" \
  "$r2k_filler" "$slots_r2k/HIMMEL-t9801-filler/pid" "$slots_r2k/HIMMEL-t9801-filler/lane")"
: > "$W/err.log"
r2k_out="$(SUT="$lt_r2k/scripts/lib/usage-preflight.sh" run_pf "$slots_r2k" "$p3" CADENCE_USAGE_LAUNCH=1 CADENCE_USAGE_WORKER=HIMMEL-t9801-r2k HIMMEL_FLEET_CAP=4)"
check "(R2k) the last slot taken during the loss -> refused" SKIPPED-FLEET "$r2k_out"
err_has "(R2k) re-runs after the post-reservation loss" 'admission lock lost (post-reserve) — re-running admission (1 of 2)'
err_has "(R2k) the re-run decides on the fresh census" 'fleet at/over cap (4/4)'
check "(R2k) no slot for the worker" 0 "$([ -e "$slots_r2k/HIMMEL-t9801-r2k" ] && echo 1 || echo 0)"
kill "$r2k_filler" 2>/dev/null; wait "$r2k_filler" 2>/dev/null

sleep 120 & r2s_holder=$!
slots_r2s="$(mktemp -d "$W/slots-r2s.XXXXXX")" || exit 1
r2s_hook() {
  printf '%s\n' '#!/usr/bin/env bash' '[ "$1" = post-reserve ] || exit 0' \
    "[ -e '$2' ] && exit 0" "printf '%s %s\n' \"\$1\" \"\$2\" > '$2'" \
    "rm -rf '$3/.admit'" "printf '%s\n' $r2s_holder > \"\$2/pid\"" > "$1"
  chmod +x "$1"
}
r2s_hook "$W/hook-r2s" "$W/r2s.rec" "$slots_r2s"
: > "$W/err.log"
run_pf "$slots_r2s" "$p0" CADENCE_USAGE_LAUNCH=1 CADENCE_USAGE_WORKER=HIMMEL-t9802-r2s HIMMEL_FLEET_CAP=4 FLEET_ADMIT_TEST_HOOK="$W/hook-r2s" >/dev/null
check "(R2s) the hook fired at post-reserve with the slot's path" "post-reserve $slots_r2s/HIMMEL-t9802-r2s" "$(cat "$W/r2s.rec" 2>/dev/null)"
check "(R2s) the slot now held by another pid is left in place" "$r2s_holder" "$(cat "$slots_r2s/HIMMEL-t9802-r2s/pid" 2>/dev/null)"
err_has "(R2s) re-runs after the post-reservation loss" 'admission lock lost (post-reserve) — re-running admission (1 of 2)'
lt_r2sc="$W/lt-r2sc"; mk_loss_tree "$lt_r2sc" none once
ln -sf "$SUT_LIB/fleet-reservation-key.sh" "$lt_r2sc/scripts/lib/fleet-reservation-key.sh"
r2sc_line="$(grep -nF 'if [ "$(cat "$SLOTS/$_fleet_resv_key/pid"' "$lt_r2sc/scripts/lib/usage-preflight.sh" | cut -d: -f1)"
if [ -n "$r2sc_line" ] && [ "$(printf '%s\n' "$r2sc_line" | wc -l | tr -d ' ')" = 1 ]; then
  awk -v n="$r2sc_line" 'NR == n { $0 = "        if true; then" } 1' "$SUT_LIB/usage-preflight.sh" > "$lt_r2sc/scripts/lib/usage-preflight.sh"
  slots_r2sc="$(mktemp -d "$W/slots-r2sc.XXXXXX")" || exit 1
  r2s_hook "$W/hook-r2sc" "$W/r2sc.rec" "$slots_r2sc"
  SUT="$lt_r2sc/scripts/lib/usage-preflight.sh" run_pf "$slots_r2sc" "$p0" CADENCE_USAGE_LAUNCH=1 CADENCE_USAGE_WORKER=HIMMEL-t9802-r2s HIMMEL_FLEET_CAP=4 FLEET_ADMIT_TEST_HOOK="$W/hook-r2sc" >/dev/null
  check "(R2s) control: the hook fired in the copy" 1 "$([ -e "$W/r2sc.rec" ] && echo 1 || echo 0)"
  check "(R2s) control: without the pid check the other launch's slot is removed" 0 "$([ "$(cat "$slots_r2sc/HIMMEL-t9802-r2s/pid" 2>/dev/null)" = "$r2s_holder" ] && echo 1 || echo 0)"
else
  FAIL=$((FAIL+1)); echo "FAIL - (R2s) control: the slot's pid check is not one line in the preflight"
fi
kill "$r2s_holder" 2>/dev/null; wait "$r2s_holder" 2>/dev/null

lt_r2p="$W/lt-r2p"; mk_loss_tree "$lt_r2p" top once
slots_r2p="$(mktemp -d "$W/slots-r2p.XXXXXX")" || exit 1
: > "$W/err.log"
r2p_out="$(SUT="$lt_r2p/scripts/lib/usage-preflight.sh" run_pf "$slots_r2p" "$p0" CADENCE_USAGE_LAUNCH=1 CADENCE_USAGE_WORKER=HIMMEL-t9803-r2p HIMMEL_FLEET_CAP=4)"
check "(R2p) the loss trigger fired" 1 "$([ -e "$lt_r2p/marks/fired" ] && echo 1 || echo 0)"
check "(R2p) a lock lost before the reservation, once -> admitted" PROCEED "$r2p_out"
err_has "(R2p) the pre-reservation check re-runs the admission" 'admission lock lost (pre-reserve) — re-running admission (1 of 2)'
check "(R2p) one slot" 1 "$(count_resv "$slots_r2p")"

r3_run() {
  local label="$1" c2="$2" c3="${3:-:}" ps slots
  shift 3
  ps="$W/ps-$label"; slots="$(mktemp -d "$W/slots-$label.XXXXXX")" || exit 1
  mk_ps_calls "$ps" "${c2//@SLOTS@/$slots}" "$c3"
  : > "$W/err.log"
  r3_slots="$slots"
  r3_out="$(run_pf "$slots" "$ps" CADENCE_USAGE_WORKER="HIMMEL-t9804-$label" HIMMEL_FLEET_CAP=4 "$@")"
}
R3_LOSS='rm -rf "@SLOTS@/.admit"'
r3_run r3 "$R3_LOSS" : CADENCE_USAGE_LAUNCH=1
check "(R3) a lock lost during the in-lock census -> admitted" PROCEED "$r3_out"
err_has "(R3) the in-lock check re-runs the admission" 'admission lock lost (in-lock) — re-running admission (1 of 2)'
check "(R3) one slot" 1 "$(count_resv "$r3_slots")"
r3_run r3b0 "$R3_LOSS" : CADENCE_USAGE_LAUNCH=1 FLEET_ADMIT_LAUNCH_WAIT_SECS=0
check "(R3b) budget 0 -> refused" SKIPPED-FLEET "$r3_out"
err_has "(R3b) budget 0 names the lost lock" 'was lost during admission (in-lock) and the re-admissions did not keep it'
err_lacks "(R3b) budget 0 does not re-run" 're-running admission'
r3_run r3bx "$R3_LOSS" : CADENCE_USAGE_LAUNCH=1 _FLEET_READMIT_N=x
check "(R3b) a counter that is not 0 or 1 -> refused" SKIPPED-FLEET "$r3_out"
err_has "(R3b) counter x names the lost lock" 'was lost during admission (in-lock) and the re-admissions did not keep it'
err_lacks "(R3b) counter x does not re-run" 're-running admission'
r3_run r3t "$R3_LOSS" : CADENCE_USAGE_LAUNCH=1 FLEET_ADMIT_LAUNCH_WAIT_SECS=10 _FLEET_ADMIT_T0="$(( $(date +%s) - 12 ))"
check "(R3t) an inherited clock inside the window, budget spent -> refused" SKIPPED-FLEET "$r3_out"
err_has "(R3t) names the lost lock" 'was lost during admission (in-lock) and the re-admissions did not keep it'
err_lacks "(R3t) does not re-run" 're-running admission'
r3tc_epoch="$(date +%s)"
r3_run r3tc "sleep 3; $R3_LOSS" "[ ! -r /proc/\$PPID/environ ] || tr '\\0' '\\n' < /proc/\$PPID/environ > '$W/r3tc.env'; date +%s > '$W/r3tc.t3'; sleep 21" \
  CADENCE_USAGE_LAUNCH=1 FLEET_ADMIT_LAUNCH_WAIT_SECS=20 _FLEET_ADMIT_T0="$(( r3tc_epoch - 100 ))"
check "(R3tc) re-admitted, its claim try made with the budget spent -> admitted" PROCEED "$r3_out"
err_has "(R3tc) re-runs once" 'admission lock lost (in-lock) — re-running admission (1 of 2)'
if [ -r /proc/self/environ ]; then
r3tc_t0="$(sed -n 's/^_FLEET_ADMIT_T0=//p' "$W/r3tc.env" 2>/dev/null)"
r3tc_t3="$(cat "$W/r3tc.t3" 2>/dev/null)"
check "(R3tc) pass 2 carries pass 1's clock, set at the noted epoch" 1 \
  "$(is_int "$r3tc_t0" && [ $((r3tc_t0 - r3tc_epoch)) -ge 0 ] && [ $((r3tc_t0 - r3tc_epoch)) -le 1 ] && echo 1 || echo 0)"
check "(R3tc) pass 2's clock is at least 3 s before its pre-lock census" 1 \
  "$(is_int "$r3tc_t0" && is_int "$r3tc_t3" && [ $((r3tc_t3 - r3tc_t0)) -ge 3 ] && echo 1 || echo 0)"
else
  echo "ok - (R3tc) SKIP the clock dump: /proc/self/environ is unreadable on this host"
fi
r3_run r3r "$R3_LOSS" :
check "(R3r) a plain read that loses the lock reports, never refuses" PROCEED "$r3_out"
err_lacks "(R3r) a plain read does not re-run" 're-running admission'
r3_run r3z "$R3_LOSS" : CADENCE_USAGE_LAUNCH=1 _FLEET_READMIT_N=1 _FLEET_ADMIT_T0="$(( $(date +%s) - 100 ))"
check "(R3z) a re-admitted pass with an out-of-window clock -> refused" SKIPPED-FLEET "$r3_out"
err_lacks "(R3z) its clock counts as spent, not as now" 're-running admission'
r3_run r3zc "$R3_LOSS" : CADENCE_USAGE_LAUNCH=1 _FLEET_READMIT_N=1 _FLEET_ADMIT_T0="$(date +%s)"
check "(R3z) control: a re-admitted pass inside its budget -> admitted" PROCEED "$r3_out"
err_has "(R3z) control: its second re-run" 'admission lock lost (in-lock) — re-running admission (2 of 2)'
r3_run r3x "$R3_LOSS" : CADENCE_USAGE_LAUNCH=1 FLEET_ADMIT_LAUNCH_WAIT_SECS=150 _FLEET_ADMIT_T0="$(( $(date +%s) - 93 ))"
err_lacks "(R3x) a 150 s budget is read as 90" 're-running admission'
r3_run r3xc "$R3_LOSS" : CADENCE_USAGE_LAUNCH=1 FLEET_ADMIT_LAUNCH_WAIT_SECS=120 _FLEET_ADMIT_T0="$(( $(date +%s) - 93 ))"
err_has "(R3x) control: a 120 s budget is kept" 'admission lock lost (in-lock) — re-running admission (1 of 2)'

D1_BOUNDS=(FLEET_ADMIT_LAUNCH_WAIT_SECS=2 FLEET_ADMIT_RETRY_ITERS=3)
d1_pidns="$(readlink /proc/self/ns/pid 2>/dev/null)"
d1_dead=""
for _d1_try in 1 2 3 4 5; do
  sleep 0 & _d1_p=$!; wait "$_d1_p" 2>/dev/null
  if ( . "$SUT_ROOT/scripts/lib/proc-tree.sh" && proc_tree_process_alive "$_d1_p" ); [ $? -eq 1 ]; then d1_dead="$_d1_p"; break; fi
done
d1_lock() {
  rm -rf "$1/.admit"; mkdir -p "$1/.admit"
  printf '%s\n' "$(( $(date +%s) - 5 ))" > "$1/.admit/acquired"
  printf '%s\n' "$2" > "$1/.admit/pid"
  if [ "${3:-}" != - ]; then printf '%s\n' "${3:-$d1_pidns}" > "$1/.admit/pidns"; fi
}
d1_state() { echo "$(cat "$1/.admit/acquired" 2>/dev/null) $(cat "$1/.admit/pid" 2>/dev/null) $(cat "$1/.admit/pidns" 2>/dev/null)"; }
if [ -z "$d1_dead" ] || [ -z "$d1_pidns" ]; then
  echo "ok - (D1) SKIP: no confirmed-dead pid drawn in 5 tries, or no /proc/self/ns/pid"
else
  slots_d1="$(mktemp -d "$W/slots-d1.XXXXXX")" || exit 1
  d1_lock "$slots_d1" "$d1_dead"
  : > "$W/err.log"
  d1_out="$(run_pf "$slots_d1" "$p0" CADENCE_USAGE_LAUNCH=1 CADENCE_USAGE_WORKER=HIMMEL-t9806-d1 HIMMEL_FLEET_CAP=4 "${D1_BOUNDS[@]}")"
  check "(D1) a 5 s old lock with a dead holder in this pid namespace -> admitted" PROCEED "$d1_out"
  err_has "(D1) ... reclaimed from the dead holder at once" "from a dead holder pid $d1_dead (age "
  sleep 120 & d1_live=$!
  d1_lock "$slots_d1" "$d1_live"
  : > "$W/err.log"
  d1c_out="$(run_pf "$slots_d1" "$p0" CADENCE_USAGE_LAUNCH=1 CADENCE_USAGE_WORKER=HIMMEL-t9807-d1c HIMMEL_FLEET_CAP=4 "${D1_BOUNDS[@]}")"
  check "(D1c) control: a live holder -> refused" SKIPPED-FLEET "$d1c_out"
  err_has "(D1c) ... naming the live holder" "holder pid $d1_live "
  for d1n in "other:pid:[1]" "nofile:-" "emptypid:"; do
    case "$d1n" in
      other:*) d1_lock "$slots_d1" "$d1_dead" "pid:[1]" ;;
      nofile:*) d1_lock "$slots_d1" "$d1_dead" - ;;
      emptypid:*) d1_lock "$slots_d1" "" ;;
    esac
    d1n_before="$(d1_state "$slots_d1")"
    : > "$W/err.log"
    d1n_out="$(run_pf "$slots_d1" "$p0" CADENCE_USAGE_LAUNCH=1 CADENCE_USAGE_WORKER=HIMMEL-t9808-d1n HIMMEL_FLEET_CAP=4 "${D1_BOUNDS[@]}")"
    check "(D1n ${d1n%%:*}) not confirmed dead in this namespace -> refused" SKIPPED-FLEET "$d1n_out"
    check "(D1n ${d1n%%:*}) ... the lock untouched" "$d1n_before" "$(d1_state "$slots_d1")"
  done
  d1s_hook() {
    printf '%s\n' '#!/usr/bin/env bash' '[ "$1" = gate-made ] || exit 0' "[ -e '$2' ] && exit 0" \
      "printf '%s\n' \"\$1\" > '$2'" "printf '%s\n' $d1_live > '$3/.admit/pid'" > "$1"
    chmod +x "$1"
  }
  d1_lock "$slots_d1" "$d1_dead"
  d1s_hook "$W/hook-d1s" "$W/d1s.rec" "$slots_d1"
  : > "$W/err.log"
  d1s_out="$(run_pf "$slots_d1" "$p0" CADENCE_USAGE_LAUNCH=1 CADENCE_USAGE_WORKER=HIMMEL-t9809-d1s HIMMEL_FLEET_CAP=4 FLEET_ADMIT_TEST_HOOK="$W/hook-d1s" "${D1_BOUNDS[@]}")"
  check "(D1s) the gate-made hook fired" gate-made "$(cat "$W/d1s.rec" 2>/dev/null)"
  check "(D1s) a same-second live claim made under the gate wait -> refused" SKIPPED-FLEET "$d1s_out"
  check "(D1s) ... the swapped lock untouched" "$d1_live" "$(cat "$slots_d1/.admit/pid" 2>/dev/null)"
  lt_d1s="$W/lt-d1s"; mk_loss_tree "$lt_d1s" none once
  ln -sf "$SUT_LIB/fleet-reservation-key.sh" "$lt_d1s/scripts/lib/fleet-reservation-key.sh"
  d1s_line="$(grep -nF '_fleet_pid_confirmed_dead "$admit" "$4" || return 1' "$SUT_LIB/usage-preflight.sh" | cut -d: -f1)"
  if [ -n "$d1s_line" ] && [ "$(printf '%s\n' "$d1s_line" | wc -l | tr -d ' ')" = 1 ]; then
    awk -v n="$d1s_line" 'NR == n { $0 = "    :" } 1' "$SUT_LIB/usage-preflight.sh" > "$lt_d1s/scripts/lib/usage-preflight.sh"
    d1_lock "$slots_d1" "$d1_dead"
    d1s_hook "$W/hook-d1sc" "$W/d1sc.rec" "$slots_d1"
    d1sc_out="$(SUT="$lt_d1s/scripts/lib/usage-preflight.sh" run_pf "$slots_d1" "$p0" CADENCE_USAGE_LAUNCH=1 CADENCE_USAGE_WORKER=HIMMEL-t9810-d1sc HIMMEL_FLEET_CAP=4 FLEET_ADMIT_TEST_HOOK="$W/hook-d1sc" "${D1_BOUNDS[@]}")"
    check "(D1s) control: without the pid re-check the swapped live claim is stolen" PROCEED "$d1sc_out"
  else
    FAIL=$((FAIL+1)); echo "FAIL - (D1s) control: the gated pid re-check is not one line in the preflight"
  fi
  kill "$d1_live" 2>/dev/null; wait "$d1_live" 2>/dev/null
fi

sleep 60 & b1_holder=$!
slots_b1="$(mktemp -d "$W/slots-b1.XXXXXX")" || exit 1
mkdir -p "$slots_b1/.admit"; date +%s > "$slots_b1/.admit/acquired"; printf '%s\n' "$b1_holder" > "$slots_b1/.admit/pid"
( sleep 8; rm -rf "$slots_b1/.admit" ) & b1_release=$!
: > "$W/err.log"
b1_start="$(date +%s)"
b1_out="$(run_pf "$slots_b1" "$p0" CADENCE_USAGE_LAUNCH=1 CADENCE_USAGE_WORKER=HIMMEL-t9805-b1 HIMMEL_FLEET_CAP=4 FLEET_ADMIT_LAUNCH_WAIT_SECS=15)"
b1_secs=$(( $(date +%s) - b1_start ))
wait "$b1_release" 2>/dev/null
check "(B1) a live holder that releases after 8 s, budget 15 s -> admitted" PROCEED "$b1_out"
check "(B1) ... after the release, not before" 1 "$([ "$b1_secs" -ge 7 ] && echo 1 || echo 0)"
check "(B1) the release prints the hold line" 1 "$(grep -cE '^bank-preflight: admission lock held [0-9]+s$' "$W/err.log")"
mkdir -p "$slots_b1/.admit"; date +%s > "$slots_b1/.admit/acquired"; printf '%s\n' "$b1_holder" > "$slots_b1/.admit/pid"
: > "$W/err.log"
b1c_start="$(date +%s)"
b1c_out="$(run_pf "$slots_b1" "$p0" HIMMEL_FLEET_CAP=4)"
b1c_secs=$(( $(date +%s) - b1c_start ))
check "(B1c) a plain read behind a live holder reports" PROCEED "$b1c_out"
check "(B1c) ... within its own few seconds, not a launch budget" 1 "$([ "$b1c_secs" -le 12 ] && echo 1 || echo 0)"
err_has "(B1c) ... naming the busy lock" 'could not acquire the fleet admission lock'
err_lacks "(B1c) a plain read does not re-run" 're-running admission'
mkdir -p "$slots_b1/.admit"; date +%s > "$slots_b1/.admit/acquired"; printf '%s\n' "$b1_holder" > "$slots_b1/.admit/pid"
: > "$W/err.log"
b1z_out="$(run_pf "$slots_b1" "$p0" CADENCE_USAGE_LAUNCH=1 CADENCE_USAGE_WORKER=HIMMEL-t9811-b1z HIMMEL_FLEET_CAP=4 FLEET_ADMIT_LAUNCH_WAIT_SECS=0 FLEET_ADMIT_RETRY_ITERS=08 FLEET_ADMIT_RETRY_SLEEP=0.01)"
check "(B1z) a zero-padded try count behind a live holder -> refused as busy" SKIPPED-FLEET "$b1z_out"
err_has "(B1z) ... after its 8 tries, read as decimal" 'after 8 retries'
kill "$b1_holder" 2>/dev/null; wait "$b1_holder" 2>/dev/null

wave() {
  local label="$1" cap="$2" i ps
  local -a pids=() callers=()
  ps="$W/ps-$label"
  printf '{"policy":{"HIMMEL_FLEET_CAP":%s}}\n' "$cap" > "$HOME/.himmel/config.json"
  mkdir -p "$ps/proc"
  printf '%s\n' '#!/usr/bin/env bash' 'sleep 1' 'exit 0' > "$ps/ps"; chmod +x "$ps/ps"
  wave_slots="$(mktemp -d "$W/slots-$label.XXXXXX")" || exit 1
  : > "$W/err.log"; rm -f "$W/go-$label"
  for i in 1 2 3 4 5 6 7 8 9 10 11; do
    sleep 300 & callers+=("$!")
    ( while [ ! -e "$W/go-$label" ]; do sleep 0.01; done
      run_pf "$wave_slots" "$ps" CADENCE_USAGE_LAUNCH=1 CADENCE_USAGE_WORKER="HIMMEL-t98$i-$label" CADENCE_USAGE_CALLER_PID="$!" > "$W/out-$label-$i"
    ) & pids+=("$!")
  done
  ( sleep 300; for i in "${pids[@]}"; do kill "$i" 2>/dev/null; done ) & local watchdog=$!
  touch "$W/go-$label"
  wait "${pids[@]}" 2>/dev/null
  kill "$watchdog" 2>/dev/null; wait "$watchdog" 2>/dev/null
  kill "${callers[@]}" 2>/dev/null
  wait "${callers[@]}" 2>/dev/null
  wave_ok=$(cat "$W"/out-"$label"-* 2>/dev/null | grep -c '^PROCEED$')
  wave_cap_refused=$(grep -c 'fleet at/over cap' "$W/err.log")
  printf '{"policy":{"HIMMEL_FLEET_CAP":4}}\n' > "$HOME/.himmel/config.json"
}
wave w1 20
check "(W1) 11 back-to-back declared launches, cap 20 -> all 11 admitted" 11 "$wave_ok"
check "(W1) ... 11 slots" 11 "$(count_resv "$wave_slots")"
check "(W1) ... 11 hold lines" 11 "$(grep -cE '^bank-preflight: admission lock held [0-9]+s$' "$W/err.log")"
check "(W1) ... none refused as busy" 0 "$(grep -c 'could not acquire the fleet admission lock' "$W/err.log")"
w1_max="$(sed -n 's/^bank-preflight: admission lock held \([0-9]*\)s$/\1/p' "$W/err.log" | sort -n | tail -1)"
echo "# (W1) the largest hold: ${w1_max:-?}s"
wave w1c 8
check "(W1c) control: at cap 8 exactly 8 admitted" 8 "$wave_ok"
check "(W1c) ... 3 refused at the cap" 3 "$wave_cap_refused"
check "(W1c) ... 8 slots" 8 "$(count_resv "$wave_slots")"

echo "--- $PASS passed, $FAIL failed ---"
[ "$FAIL" -eq 0 ]
