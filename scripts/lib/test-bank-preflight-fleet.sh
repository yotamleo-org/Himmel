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
set -uo pipefail
REPO="$(cd "$(dirname "$0")/../.." && pwd)"
SUT="${FLEET_SUT:-$REPO/scripts/lib/usage-preflight.sh}"
PASS=0; FAIL=0
W="$(mktemp -d -t bank-preflight-fleet.XXXXXX)" || { echo "FAIL - could not create scratch dir via mktemp" >&2; exit 1; }
if [ -z "$W" ] || [ ! -d "$W" ]; then echo "FAIL - mktemp returned an empty/invalid scratch dir" >&2; exit 1; fi
trap 'rm -rf "$W"' EXIT
NOW="$(date +%s)"

export HOME="$W/home"; mkdir -p "$HOME/.himmel"
printf '%s' '{"oauthAccount":{"accountUuid":"uuid-fleet-test"}}' > "$HOME/.claude.json"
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

run_pf() {
  local slots="$1" dir="$2"; shift 2
  env FLEET_CAP_OK= CADENCE_USAGE_LAUNCH= CADENCE_USAGE_CALLER_PID="$$" "$@" HIMMEL_FLEET_SLOTS="$slots" FLEET_PS_CMD="$dir/ps" FLEET_PROC="$dir/proc" \
    CADENCE_USAGE_CACHE="$W/c.json" CADENCE_USAGE_SKIP_REFRESH=1 CADENCE_USAGE_LEDGER="$W/ledger.jsonl" \
    bash "$SUT" </dev/null 2>>"$W/err.log"
}

p0="$W/ps0"; mk_ps_stub "$p0"
p3="$W/ps3"; mk_ps_stub "$p3" \
  '9001:claude:--model claude-opus-5 -n HIMMEL-t1000-worker load doc' \
  '9002:claude:--model claude-opus-5 -n HIMMEL-t1001-worker load doc' \
  '9003:claude:--model claude-opus-5 -n HIMMEL-t1002-worker load doc'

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

slots_e="$(mktemp -d "$W/slots-e.XXXXXX")" || { echo "FAIL - could not create slots-e scratch dir" >&2; exit 1; }
e_out="$(run_pf "$slots_e" "$p3" CADENCE_USAGE_WORKER=HIMMEL-t9005-infoleg HIMMEL_FLEET_CAP=4)"
check "(e) informational read (no CADENCE_USAGE_LAUNCH), 3 live, cap 4 -> PROCEED" PROCEED "$e_out"
e_entries=0
for _e_dir in "$slots_e"/*/; do
  [ -d "$_e_dir" ] || continue
  e_entries=$((e_entries + 1))
done
check "(e) informational read creates no reservation directory" 0 "$e_entries"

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
g_hashkey="$(printf '%s' "$g_longleg" | cksum | awk '{print $1}')"
if [ -f "$slots_g/$g_hashkey/expires" ]; then
  PASS=$((PASS+1)); echo "ok - (g) reserves under a bounded hashed key instead of proceeding uncounted"
else
  FAIL=$((FAIL+1)); echo "FAIL - (g) no hashed-key reservation created for the over-length name"
fi

slots_h="$(mktemp -d "$W/slots-h.XXXXXX")" || { echo "FAIL - could not create slots-h scratch dir" >&2; exit 1; }
mkdir -p "$slots_h/.admit"
printf '%s\n' "$((NOW - 61))" > "$slots_h/.admit/acquired"
printf '%s\n' "$$" > "$slots_h/.admit/pid"
admit_before="$(cat "$slots_h/.admit/acquired") $(cat "$slots_h/.admit/pid")"
: > "$W/err.log"
h_out="$(run_pf "$slots_h" "$p0" CADENCE_USAGE_LAUNCH=1 CADENCE_USAGE_WORKER=HIMMEL-t9007-livepid HIMMEL_FLEET_CAP=4 FLEET_ADMIT_RETRY_ITERS=3 FLEET_ADMIT_RETRY_SLEEP=0.01)"
check "(h) stale .admit (61s old) held by a LIVE pid -> not reclaimed, SKIPPED-FLEET after retries" SKIPPED-FLEET "$h_out"
admit_after="$(cat "$slots_h/.admit/acquired" 2>/dev/null) $(cat "$slots_h/.admit/pid" 2>/dev/null)"
check "(h) .admit acquired/pid files untouched (no steal attempted against a live holder)" "$admit_before" "$admit_after"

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

slots_i2="$(mktemp -d "$W/slots-i2.XXXXXX")" || { echo "FAIL - could not create slots-i2 scratch dir" >&2; exit 1; }
cnt_i2="$W/ps-count-i2"
pi2="$W/ps-i2"; mk_ps_fail_second_stub "$pi2" "$cnt_i2"
i2_out="$(run_pf "$slots_i2" "$pi2" CADENCE_USAGE_LAUNCH=1 CADENCE_USAGE_WORKER=HIMMEL-t9009-censusfailbypass HIMMEL_FLEET_CAP=4 FLEET_CAP_OK=1)"
check "(i2) in-lock census failure with FLEET_CAP_OK=1 -> PROCEED (bypass still applies)" PROCEED "$i2_out"

slots_j="$(mktemp -d "$W/slots-j.XXXXXX")" || { echo "FAIL - could not create slots-j scratch dir" >&2; exit 1; }
: > "$W/err.log"
j_out="$(run_pf "$slots_j" "$p0" CADENCE_USAGE_LAUNCH=1 CADENCE_USAGE_WORKER=.hidden-worker HIMMEL_FLEET_CAP=4)"
check "(j) dot-prefixed CADENCE_USAGE_WORKER, 0 live, cap 4 -> PROCEED (rejected, not reserved)" PROCEED "$j_out"
if [ -e "$slots_j/.hidden-worker" ]; then
  FAIL=$((FAIL+1)); echo "FAIL - (j) a dot-prefixed reservation dir should never exist on disk"
else
  PASS=$((PASS+1)); echo "ok - (j) no reservation directory left behind for the dot-prefixed name"
fi
j_hashkey="$(printf '%s' .hidden-worker | cksum | awk '{print $1}')"
if [ -f "$slots_j/$j_hashkey/expires" ]; then
  PASS=$((PASS+1)); echo "ok - (j) reserves under a bounded hashed key instead of proceeding uncounted"
else
  FAIL=$((FAIL+1)); echo "FAIL - (j) no hashed-key reservation created for the dot-prefixed name"
fi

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
slots_k2="$(mktemp -d "$W/slots-k2.XXXXXX")" || { echo "FAIL - could not create slots-k2 scratch dir" >&2; exit 1; }
k2_out="$(
  # shellcheck disable=SC2317,SC2329,SC2059  # exported into the run_pf bash; shadows the builtin only inside this subshell (no apostrophe in a $( ) comment, bash 3.2)
  printf() { if [ "${1:-}" = '%s\n' ] && [ "${2:-}" = 424242 ]; then return 1; fi; builtin printf "$@"; }
  export -f printf
  run_pf "$slots_k2" "$p0" CADENCE_USAGE_LAUNCH=1 CADENCE_USAGE_WORKER=HIMMEL-t9020-pidwriteok HIMMEL_FLEET_CAP=4 CADENCE_USAGE_CALLER_PID=424243
)"
check "(k) control: a different caller pid, same shim -> PROCEED" PROCEED "$k2_out"

count_resv() { local n=0 d; for d in "$1"/*/; do [ -d "$d" ] && n=$((n+1)); done; echo "$n"; }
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
reserve_then_live "l1 space in name (documented over-count)" "HIMMEL-t9500-foo bar" "HIMMEL-t9500-foo bar" counted
reserve_then_live "l2 slash in name (hashed key)" "HIMMEL-t9501/x" "HIMMEL-t9501/x"
l3_long="HIMMEL-t9502-$(printf 'x%.0s' $(seq 1 300))"
reserve_then_live "l3 over NAME_MAX (hashed key)" "$l3_long" "$l3_long"
reserve_then_live "l0 control same name" "HIMMEL-t9503-plain" "HIMMEL-t9503-plain"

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

mk_argv_stub() {
  local dir="$1" pid="$2" shown="$3" exact="$4"
  mkdir -p "$dir/proc/$pid"
  printf '%s' claude > "$dir/proc/$pid/comm"
  printf '%s %s\n' "$pid" "--model claude-opus-5 -n $shown load doc" > "$dir/ps.data"
  printf '%s\0' claude --model claude-opus-5 -n "$exact" load doc > "$dir/proc/$pid/cmdline"
  printf '%s\n' '#!/usr/bin/env bash' "cat '$dir/ps.data'" > "$dir/ps"
  chmod +x "$dir/ps"
}
p_live() {
  local pp
  pp="$(mktemp -d "$W/ps-p.XXXXXX")" || { echo "FAIL - could not create ps-p scratch dir" >&2; exit 1; }
  mk_argv_stub "$pp" 9001 "$2" "$3"
  : > "$W/err.log"
  run_pf "$1" "$pp" HIMMEL_FLEET_CAP=4 >/dev/null
}
p_expect() {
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
p_case() {
  local slots out
  slots="$(mktemp -d "$W/slots-p.XXXXXX")" || { echo "FAIL - could not create slots-p scratch dir" >&2; exit 1; }
  out="$(run_pf "$slots" "$p0" CADENCE_USAGE_LAUNCH=1 CADENCE_USAGE_WORKER="$2" HIMMEL_FLEET_CAP=4)"
  check "($1) setup: declared launch -> PROCEED, reservation created" PROCEED "$out"
  p_live "$slots" "$3" "$4"
  p_expect "$1" "$slots" "$5"
}
p_case "p1 plain reservation, live shares the first token" "HIMMEL-t9600" "HIMMEL-t9600 anything" "HIMMEL-t9600 anything" kept
p_case "p2 slash reservation, live shares the first token" "HIMMEL-t9601/x" "HIMMEL-t9601/x other" "HIMMEL-t9601/x other" kept
p_case "p3 whitespace reservation, identical live full name" "HIMMEL-t9602-foo bar" "HIMMEL-t9602-foo bar" "HIMMEL-t9602-foo bar" consumed
p_case "p4 control same name, cmdline present" "HIMMEL-t9603-plain" "HIMMEL-t9603-plain" "HIMMEL-t9603-plain" consumed
p5a_nl=$'\n'
p_case "p5a live name with a trailing newline" "HIMMEL-t9604-x" "HIMMEL-t9604-x?" "HIMMEL-t9604-x$p5a_nl" kept
p5b_exact="$(printf 'HIMMEL-t9605-a\nHIMMEL-t9606-b')"
p_case "p5b live name embedding a second line" "HIMMEL-t9606-b" "HIMMEL-t9605-a?HIMMEL-t9606-b" "$p5b_exact" kept

for p6 in "$(printf 'HIMMEL-t9607/x\nother')" "$(printf 'HIMMEL-t9608\tx')" "$(printf 'HIMMEL-t9609\rx')"; do
  slots_p6="$(mktemp -d "$W/slots-p6.XXXXXX")" || { echo "FAIL - could not create slots-p6 scratch dir" >&2; exit 1; }
  : > "$W/ledger.jsonl"
  p6_out="$(run_pf "$slots_p6" "$p0" CADENCE_USAGE_LAUNCH=1 CADENCE_USAGE_WORKER="$p6" HIMMEL_FLEET_CAP=4)"
  check "(p6) a control character in the worker name -> SKIPPED-FLEET, not PROCEED" SKIPPED-FLEET "$p6_out"
  check "(p6) no reservation left behind for a control-character name" 0 "$(count_resv "$slots_p6")"
  check "(p6) the ledger gets exactly one record for the refused name" 1 "$(grep -c '' "$W/ledger.jsonl")"
  check "(p6) the ledger record carries no raw control character" 0 "$(tr -d '\n' < "$W/ledger.jsonl" | tr -cd '[:cntrl:]' | wc -c | tr -d ' ')"
done
slots_p6b="$(mktemp -d "$W/slots-p6b.XXXXXX")" || { echo "FAIL - could not create slots-p6b scratch dir" >&2; exit 1; }
: > "$W/ledger.jsonl"
run_pf "$slots_p6b" "$p0" CADENCE_USAGE_LAUNCH=1 CADENCE_USAGE_WORKER='HIMMEL-t9611"x\y' HIMMEL_FLEET_CAP=4 >/dev/null
check "(p6b) a quote/backslash in the worker name is escaped in the ledger record" 1 "$(grep -cF 'HIMMEL-t9611\"x\\y' "$W/ledger.jsonl")"
slots_p7="$(mktemp -d "$W/slots-p7.XXXXXX")" || { echo "FAIL - could not create slots-p7 scratch dir" >&2; exit 1; }
mkdir -p "$slots_p7/4242"
printf '%s\n' "$((NOW + 600))" > "$slots_p7/4242/expires"; printf '%s\n' "$$" > "$slots_p7/4242/pid"
printf '%s\n%s\n' "HIMMEL-t9610/x" "other" > "$slots_p7/4242/name"
p_live "$slots_p7" "HIMMEL-t9610/x" "HIMMEL-t9610/x"
p_expect "p7 multi-line name file" "$slots_p7" kept
slots_p7b="$(mktemp -d "$W/slots-p7b.XXXXXX")" || { echo "FAIL - could not create slots-p7b scratch dir" >&2; exit 1; }
mkdir -p "$slots_p7b/4243"
printf '%s\n' "$((NOW + 600))" > "$slots_p7b/4243/expires"; printf '%s\n' "$$" > "$slots_p7b/4243/pid"
printf '%s\n\n' "HIMMEL-t9611-x" > "$slots_p7b/4243/name"
p_live "$slots_p7b" "HIMMEL-t9611-x" "HIMMEL-t9611-x"
p_expect "p7b name file with extra trailing blank lines" "$slots_p7b" kept
slots_p7c="$(mktemp -d "$W/slots-p7c.XXXXXX")" || { echo "FAIL - could not create slots-p7c scratch dir" >&2; exit 1; }
mkdir -p "$slots_p7c/4244"
printf '%s\n' "$((NOW + 600))" > "$slots_p7c/4244/expires"; printf '%s\n' "$$" > "$slots_p7c/4244/pid"
printf 'HIMMEL-t9612-x\0other\n' > "$slots_p7c/4244/name"
p_live "$slots_p7c" "HIMMEL-t9612-x" "HIMMEL-t9612-x"
p_expect "p7c name file with an embedded NUL" "$slots_p7c" kept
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

mk_wrapped_stub() {
  local dir="$1" pid="$2" name="$3" doc="$4"
  mkdir -p "$dir/proc/$pid"
  printf '%s' claude > "$dir/proc/$pid/comm"
  printf '%s %s\n' "$pid" "--model claude-opus-5 -n $name load doc" > "$dir/ps.data"
  printf '%s\n' '#!/usr/bin/env bash' "cat '$dir/ps.data'" > "$dir/ps"
  chmod +x "$dir/ps"
  printf 'claude\0--model\0claude-opus-5\0-n\0%s\0load %s and continue\0' "$name" "$doc" > "$dir/proc/$pid/cmdline"
}
ql_lockdir_stub() {
  local root="$1" doc="$2" state="$3" slug lockdir
  slug="$(basename "$doc" .md)"
  lockdir="$root/.locks/queue/$slug.lock"
  case "$state" in
    free) rm -rf "$lockdir" ;;
    held) mkdir -p "$lockdir"; printf '{"session":"stub"}\n' > "$lockdir/owner.json" ;;
  esac
}
q_run() {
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
q_run wrapped-example-above-results "- 10:00 WRAPPED — example bullet in prose, before the real Results section."$'\n'"## Results"$'\n'"- 10:00 READY — holding for GO." free 1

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

sleep 120 & s_holder=$!
slots_s="$(mktemp -d "$W/slots-s.XXXXXX")" || { echo "FAIL - could not create slots-s scratch dir" >&2; exit 1; }
mkdir -p "$slots_s/.admit"
printf '%s\n' "$((NOW - 150))" > "$slots_s/.admit/acquired"
printf '%s\n' "$s_holder" > "$slots_s/.admit/pid"
: > "$W/err.log"
s_out="$(run_pf "$slots_s" "$p0" CADENCE_USAGE_LAUNCH=1 CADENCE_USAGE_WORKER=HIMMEL-t9020-below HIMMEL_FLEET_CAP=4 FLEET_ADMIT_MAX_HOLD_SECS=600 FLEET_ADMIT_RETRY_ITERS=3 FLEET_ADMIT_RETRY_SLEEP=0.01)"
check "(s) live holder 150s old, ceiling 600s -> not reclaimed, SKIPPED-FLEET" SKIPPED-FLEET "$s_out"
if grep -q "holder pid $s_holder .*age 1[0-9][0-9]s, command: sleep" "$W/err.log"; then
  PASS=$((PASS+1)); echo "ok - (t) the refusal names the live holder (pid, age, command name)"
else
  FAIL=$((FAIL+1)); echo "FAIL - (t) refusal does not name the live holder"; tail -3 "$W/err.log"
fi
: > "$W/err.log"
u_out="$(run_pf "$slots_s" "$p0" CADENCE_USAGE_LAUNCH=1 CADENCE_USAGE_WORKER=HIMMEL-t9021-past HIMMEL_FLEET_CAP=4 FLEET_ADMIT_MAX_HOLD_SECS=100 FLEET_ADMIT_RETRY_ITERS=3 FLEET_ADMIT_RETRY_SLEEP=0.01)"
check "(u) live holder 150s old, ceiling 100s -> reclaimed, PROCEED" PROCEED "$u_out"
if grep -q "reclaiming .*holder pid $s_holder .*age 1[0-9][0-9]s" "$W/err.log"; then
  PASS=$((PASS+1)); echo "ok - (u) the reclaim logs the holder pid and age"
else
  FAIL=$((FAIL+1)); echo "FAIL - (u) reclaim did not log pid and age"; tail -3 "$W/err.log"
fi
kill "$s_holder" 2>/dev/null; wait "$s_holder" 2>/dev/null

slots_v="$(mktemp -d "$W/slots-v.XXXXXX")" || { echo "FAIL - could not create slots-v scratch dir" >&2; exit 1; }
p_steal="$W/ps-steal"; mk_ps_stub "$p_steal"
printf '%s\n' '#!/usr/bin/env bash' "[ -f '$slots_v/.admit/pid' ] && printf '%s\n' 1 > '$slots_v/.admit/pid'" "cat '$p_steal/ps.data'" > "$p_steal/ps"
: > "$W/err.log"
v_out="$(run_pf "$slots_v" "$p_steal" CADENCE_USAGE_LAUNCH=1 CADENCE_USAGE_WORKER=HIMMEL-t9022-stolen HIMMEL_FLEET_CAP=4)"
check "(v) lock reclaimed mid-section -> resumed holder refuses, SKIPPED-FLEET" SKIPPED-FLEET "$v_out"
if grep -q "was reclaimed while this preflight held it" "$W/err.log"; then
  PASS=$((PASS+1)); echo "ok - (v) the refusal says the lock was reclaimed"
else
  FAIL=$((FAIL+1)); echo "FAIL - (v) no reclaimed-lock message"; tail -3 "$W/err.log"
fi
check "(v) no reservation was created by the displaced holder" 0 "$(find "$slots_v" -mindepth 1 -maxdepth 1 -type d ! -name '.*' | wc -l | tr -d ' ')"

sleep 120 & w_holder=$!
slots_w="$(mktemp -d "$W/slots-w.XXXXXX")" || { echo "FAIL - could not create slots-w scratch dir" >&2; exit 1; }
mkdir -p "$slots_w/.admit"
printf '%s\n' "$w_holder" > "$slots_w/.admit/pid"
printf '%s\n' "$(( $(date +%s) - 97 ))" > "$slots_w/.admit/acquired"
w_below="$(run_pf "$slots_w" "$p0" CADENCE_USAGE_LAUNCH=1 CADENCE_USAGE_WORKER=HIMMEL-t9023-below HIMMEL_FLEET_CAP=4 FLEET_ADMIT_MAX_HOLD_SECS=100 FLEET_ADMIT_RETRY_ITERS=3 FLEET_ADMIT_RETRY_SLEEP=0.01)"
check "(w) age just under the ceiling -> not reclaimed" SKIPPED-FLEET "$w_below"
printf '%s\n' "$(( $(date +%s) - 100 ))" > "$slots_w/.admit/acquired"
w_at="$(run_pf "$slots_w" "$p0" CADENCE_USAGE_LAUNCH=1 CADENCE_USAGE_WORKER=HIMMEL-t9024-at HIMMEL_FLEET_CAP=4 FLEET_ADMIT_MAX_HOLD_SECS=100 FLEET_ADMIT_RETRY_ITERS=3 FLEET_ADMIT_RETRY_SLEEP=0.01)"
check "(w) age at the ceiling -> reclaimed" PROCEED "$w_at"

rm -rf "$slots_w/.admit"; mkdir -p "$slots_w/.admit"
printf '%s\n' "$w_holder" > "$slots_w/.admit/pid"
printf '%s\n' "$(( $(date +%s) - 70 ))" > "$slots_w/.admit/acquired"
x_below="$(run_pf "$slots_w" "$p0" CADENCE_USAGE_LAUNCH=1 CADENCE_USAGE_WORKER=HIMMEL-t9025-xlow HIMMEL_FLEET_CAP=4 FLEET_ADMIT_STALE_SECS=08 FLEET_ADMIT_RETRY_ITERS=3 FLEET_ADMIT_RETRY_SLEEP=0.01)"
check "(x) default ceiling 10 x 08s: 70s old -> not reclaimed" SKIPPED-FLEET "$x_below"
printf '%s\n' "$(( $(date +%s) - 90 ))" > "$slots_w/.admit/acquired"
x_past="$(run_pf "$slots_w" "$p0" CADENCE_USAGE_LAUNCH=1 CADENCE_USAGE_WORKER=HIMMEL-t9026-xhigh HIMMEL_FLEET_CAP=4 FLEET_ADMIT_STALE_SECS=08 FLEET_ADMIT_RETRY_ITERS=3 FLEET_ADMIT_RETRY_SLEEP=0.01)"
check "(x) default ceiling 10 x 08s: 90s old -> reclaimed" PROCEED "$x_past"
kill "$w_holder" 2>/dev/null; wait "$w_holder" 2>/dev/null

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

echo "--- $PASS passed, $FAIL failed ---"
[ "$FAIL" -eq 0 ]
