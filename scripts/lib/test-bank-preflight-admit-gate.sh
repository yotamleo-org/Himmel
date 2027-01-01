#!/usr/bin/env bash
# test-bank-preflight-admit-gate.sh — RED-first suite for the
# reclaim/release GATE around usage-preflight.sh's `.admit` admission lock.
#
set -uo pipefail
REPO="$(cd "$(dirname "$0")/../.." && pwd)"
SUT="${FLEET_SUT:-$REPO/scripts/lib/usage-preflight.sh}"
PASS=0; FAIL=0
W="$(mktemp -d -t bank-preflight-admit-gate.XXXXXX)" || { echo "FAIL - could not create scratch dir via mktemp" >&2; exit 1; }
if [ -z "$W" ] || [ ! -d "$W" ]; then echo "FAIL - mktemp returned an empty/invalid scratch dir" >&2; exit 1; fi
sleep 300 & A_PID=$!
trap 'kill "$A_PID" 2>/dev/null; rm -rf "$W"' EXIT
NOW="$(date +%s)"

count_glob() { local n=0 f; for f in "$@"; do [ -e "$f" ] && n=$((n+1)); done; echo "$n"; }
check() { if [ "$2" = "$3" ]; then PASS=$((PASS+1)); echo "ok - $1";
  else FAIL=$((FAIL+1)); echo "FAIL - $1: expected '$2' got '$3'"; fi; }

_start="$(grep -n '^_fleet_admit_stamp_or_fail() {' "$SUT" | cut -d: -f1)"
_end="$(grep -n '^fleet_n=0$' "$SUT" | cut -d: -f1)"
if [ -z "$_start" ] || [ -z "$_end" ] || [ "$_end" -le "$_start" ]; then
  echo "FAIL - could not locate the admit-lock functions in $SUT" >&2; exit 1
fi
sed -n "${_start},$((_end - 1))p" "$SUT" > "$W/fns.sh"

# shellcheck disable=SC2034 # read by the SUT functions sourced below
FLEET_ADMIT_STALE_SECS=60
# shellcheck disable=SC2034
FLEET_ADMIT_RETRY_SLEEP=0.01
# shellcheck disable=SC2034
FLEET_ADMIT_RELEASE_ITERS=3
export FLEET_ADMIT_TEST_HOOK=_t_hook

HOOK_MODE=""; HOOK_FIRED=0; MV_INJECT=""
_t_hook() {
  [ -n "$HOOK_MODE" ] || return 0
  case "$HOOK_MODE:$1" in
    dclaim:post-verify|dclaim:post-rename) HOOK_FIRED=$((HOOK_FIRED + 1)); _inject_d "$2" ;;
    release-and-claim:post-verify) HOOK_FIRED=$((HOOK_FIRED + 1)); _inject_release_and_claim "$2" ;;
    swap-fresh:post-verify) HOOK_FIRED=$((HOOK_FIRED + 1)); _inject_swap_fresh "$2" ;;
    swap-fresh-late:post-verify) HOOK_FIRED=$((HOOK_FIRED + 1)); _inject_swap_fresh "$2"; MK_LATE=4242 ;;
    pid-write-fails:post-verify) HOOK_FIRED=$((HOOK_FIRED + 1)); PRINTF_FAIL=1 ;;
    break-race:gate-break) HOOK_FIRED=$((HOOK_FIRED + 1)); HOOK_MODE=""; _inject_breaker_one "$2" ;;
    count-retry:release-retry) HOOK_FIRED=$((HOOK_FIRED + 1)) ;;
    paused-holder:post-verify) HOOK_FIRED=$((HOOK_FIRED + 1)); HOOK_MODE=""; _inject_paused_holder "$2" ;;
    paused-taker:gate-made) HOOK_FIRED=$((HOOK_FIRED + 1)); HOOK_MODE=""; _inject_paused_taker "$2" ;;
    gen-pause1:gate-break) _inject_s_pause1 ;;
  esac
  return 0
}
# shellcheck disable=SC2317  # reached through the shadowed `mv` below and _t_hook
_inject_d() {
  local saved="$HOOK_MODE" saved_mv="$MV_INJECT"
  HOOK_MODE=""; MV_INJECT=""
  _fleet_claim_admit "$1" && D_WON=1
  HOOK_MODE="$saved"; MV_INJECT="$saved_mv"
}
# shellcheck disable=SC2317
_inject_release_and_claim() {
  local saved="$HOOK_MODE"; HOOK_MODE=""
  _fleet_release_admit "$1" 2>/dev/null; REL_RC=$?
  _fleet_claim_admit "$1"; D_RC=$?
  HOOK_MODE="$saved"
}
# shellcheck disable=SC2317
_inject_swap_fresh() {
  rm -rf "$1"; mkdir "$1"; printf '%s\n' "$(date +%s)" > "$1/acquired"; printf '%s\n' "$A_PID" > "$1/pid"
}
# shellcheck disable=SC2317
_inject_breaker_one() {
  _fleet_gate_take "$1"; B1_RC=$?
}
# shellcheck disable=SC2317
_inject_paused_holder() {
  builtin printf '%s\n' "$(( $(date +%s) - 10 ))" > "$1.reclaim/acquired"
  _fleet_steal_stale_admit "$1" "$P_STALE"; B1_RC=$?
  builtin printf '%s\n' B > "$1/who" 2>/dev/null
  MV_INJECT=_inject_d
}
# shellcheck disable=SC2317
_inject_paused_taker() {
  builtin printf '%s\n' "$(( $(date +%s) - 10 ))" > "$1/acquired"
  _fleet_gate_take "$1"; B1_RC=$?; B_FENCE="${_fleet_gate_fence:-}"
}
mv() { command mv "$@"; local rc=$?; [ -n "$MV_INJECT" ] && "$MV_INJECT" "${1:-}"; return $rc; }
RM_INJECT=""; RM_GATE=""
RM_FAIL_GATE=""
# shellcheck disable=SC2317
rm() {
  if [ -n "$RM_FAIL_GATE" ]; then
    case " $* " in *" $RM_FAIL_GATE/fence."*|*" $RM_FAIL_GATE.broken."*) return 1 ;; esac
  fi
  command rm "$@"; local rc=$?; case " $* " in *" $RM_GATE/fence."*) [ -n "$RM_INJECT" ] && "$RM_INJECT" ;; esac; return $rc
}
MK_INJECT=""; MK_GATE=""; MK_LATE=""
# shellcheck disable=SC2317
mkdir() {
  if [ -n "$MK_LATE" ] && [ "$1" = "$admit" ]; then
    command mkdir "$1"; builtin printf '%s\n' "$NOW" > "$1/acquired"; builtin printf '%s\n' "$MK_LATE" > "$1/pid"
    MK_LATE=""; command mkdir -p "$1"; return
  fi
  command mkdir "$@"; local rc=$?; case " $* " in *" $MK_GATE/revoked "*) [ -n "$MK_INJECT" ] && "$MK_INJECT" ;; esac; return $rc
}
PRINTF_FAIL=0
# shellcheck disable=SC2317,SC2059
printf() { if [ "$PRINTF_FAIL" = 1 ] && [ "${1:-}" = '%s\n' ] && [ "${2:-}" = "$$" ]; then return 1; fi; builtin printf "$@"; }
D_WON=0; D_RC=""; REL_RC=""; B1_RC=""; P_STALE=""; B_FENCE=""
# shellcheck disable=SC1091
. "$W/fns.sh"

export HOME="$W/home"; mkdir -p "$HOME/.himmel"
printf '%s' '{"oauthAccount":{"accountUuid":"uuid-admit-gate-test"}}' > "$HOME/.claude.json"
export HIMMEL_POLICY_FOLLOWS_HOME=1
builtin printf '{"policy":{"HIMMEL_FLEET_CAP":4}}\n' > "$HOME/.himmel/config.json"
# shellcheck source=usage-cache-identity.sh
# shellcheck disable=SC1091
. "$REPO/scripts/lib/usage-cache-identity.sh"
ACCT="$(current_account_hash)"

mk_admit() {
  rm -rf "$1" "$1.reclaim"; mkdir "$1"; builtin printf '%s\n' "$2" > "$1/acquired"; builtin printf '%s\n' "$3" > "$1/pid"
}
mk_gate() {
  rm -rf "$1"; mkdir "$1"; builtin printf '%s\n' "$2" > "$1/acquired"; builtin printf '%s\n' "$3" > "$1/pid"
}
have_fn() { command -v "$1" >/dev/null 2>&1 && [ "$(type -t "$1")" = function ]; }

admit="$W/.admit"

bad=0
for _i in $(seq 1 20); do
  _now="$(date +%s)"
  mk_admit "$admit" "$_now" "$A_PID"
  D_WON=0; HOOK_FIRED=0; HOOK_MODE=dclaim; MV_INJECT=_inject_d
  _fleet_steal_stale_admit "$admit" "$((_now - 61))"; c_rc=$?
  HOOK_MODE=""; MV_INJECT=""
  _fleet_claim_admit "$admit"; d_after=$?
  owner="$(cat "$admit/pid" 2>/dev/null)"
  if [ "$c_rc" != 1 ] || [ "$D_WON" != 0 ] || [ "$d_after" != 1 ] || [ "$owner" != "$A_PID" ] || [ -e "$admit.reclaim" ]; then
    bad=$((bad + 1))
  fi
done
check "(a) ticket race x20: A keeps the lock, C returns 1, D refused, no gate left behind (violating runs)" 0 "$bad"

_now="$(date +%s)"
mk_admit "$admit" "$_now" "$A_PID"
rm -rf "$W"/.admit.stale.* 2>/dev/null
_fleet_steal_stale_admit "$admit" "$((_now - 61))"
victims="$(count_glob "$W"/.admit.stale.*)"
check "(a2) a mismatched reclaim creates no .stale. victim (it never renames)" 0 "$victims"

if have_fn _fleet_release_admit; then
  mk_admit "$admit" "$(date +%s)" "$$"
  mk_gate "$admit.reclaim" "$(date +%s)" "$A_PID"
  ( sleep 0.3; rm -rf "$admit.reclaim" ) & _bg=$!
  HOOK_FIRED=0; HOOK_MODE=count-retry
  FLEET_ADMIT_RELEASE_ITERS=100 _fleet_release_admit "$admit" 2>"$W/rel.err"; b_rc=$?
  HOOK_MODE=""; wait "$_bg" 2>/dev/null
  check "(b) release under a busy gate returns 0 after the gate drops" 0 "$b_rc"
  check "(b) the release removed its own admit" "gone" "$([ -e "$admit" ] && echo present || echo gone)"
  if [ "$HOOK_FIRED" -ge 1 ]; then PASS=$((PASS+1)); echo "ok - (b) the gate was genuinely busy first ($HOOK_FIRED retries observed) — not a vacuous pass"
  else FAIL=$((FAIL+1)); echo "FAIL - (b) the release never retried: the gate was not busy, so this case proved nothing"; fi
  if grep -q 'age out' "$W/rel.err"; then FAIL=$((FAIL+1)); echo "FAIL - (b) took the age-out fallback instead of waiting for the gate"
  else PASS=$((PASS+1)); echo "ok - (b) no age-out fallback taken"; fi
  check "(b) the release dropped the gate it took" "gone" "$([ -e "$admit.reclaim" ] && echo present || echo gone)"

  mk_admit "$admit" "$(date +%s)" "$$"
  mk_gate "$admit.reclaim" "$(date +%s)" "$A_PID"
  FLEET_ADMIT_RELEASE_ITERS=3 _fleet_release_admit "$admit" 2>"$W/rel2.err"; b2_rc=$?
  check "(b2) a permanently busy gate -> release gives up with rc 1" 1 "$b2_rc"
  check "(b2) ...leaving the admit in place to age out" present "$([ -e "$admit" ] && echo present || echo gone)"
  if grep -q 'age out' "$W/rel2.err"; then PASS=$((PASS+1)); echo "ok - (b2) the age-out fallback is logged to stderr"
  else FAIL=$((FAIL+1)); echo "FAIL - (b2) the age-out fallback was silent"; fi
else
  FAIL=$((FAIL+8)); echo "FAIL - (b) _fleet_release_admit does not exist (no gated release)"
fi

if have_fn _fleet_gate_take; then
  gate="$W/.gate-c"
  mk_gate "$gate" "$((NOW - 10))" 999999
  HOOK_FIRED=0; B1_RC=""; HOOK_MODE=break-race
  _fleet_gate_take "$gate"; b2_rc=$?
  HOOK_MODE=""
  check "(c) the seam fired (B1 broke the orphan while B2 was mid-break)" 1 "$HOOK_FIRED"
  check "(c) B1 won the orphan gate" 0 "$B1_RC"
  check "(c) B2 lost (one winner, not two)" 1 "$b2_rc"
  check "(c) B1's gate is still in place and fresh after B2's failed break" "held" \
    "$([ -d "$gate" ] && [ "$(cat "$gate/acquired" 2>/dev/null)" -ge "$NOW" ] && echo held || echo lost)"
  check "(c) no .broken. victim left behind" 0 "$(count_glob "$W"/.gate-c.broken.*)"
else
  FAIL=$((FAIL+5)); echo "FAIL - (c) _fleet_gate_take does not exist (no gate)"
fi

if have_fn _fleet_gate_take; then
  mk_admit "$admit" "$((NOW - 61))" 999999
  mk_gate "$admit.reclaim" "$(date +%s)" "$$"
  _fleet_steal_stale_admit "$admit" "$((NOW - 61))"; d1_rc=$?
  check "(d1) young gate held -> reclaim returns 1" 1 "$d1_rc"
  check "(d1) ...admit untouched" "$((NOW - 61))" "$(cat "$admit/acquired" 2>/dev/null)"
  check "(d1) ...gate untouched" held "$([ -d "$admit.reclaim" ] && echo held || echo lost)"
  mk_admit "$admit" "$((NOW - 61))" 999999
  mk_gate "$admit.reclaim" "$((NOW - 10))" "$$"
  _fleet_steal_stale_admit "$admit" "$((NOW - 61))"; d2_rc=$?
  check "(d2) aged gate with a LIVE recorded pid is broken -> reclaim succeeds" 0 "$d2_rc"
  check "(d2) ...gate dropped afterwards" gone "$([ -e "$admit.reclaim" ] && echo present || echo gone)"
  mk_admit "$admit" "$((NOW - 61))" 999999
  rm -rf "$admit.reclaim"; mkdir "$admit.reclaim"
  _fleet_steal_stale_admit "$admit" "$((NOW - 61))"; d3_rc=$?
  check "(d3) unstamped gate -> busy this once (rc 1)" 1 "$d3_rc"
  check "(d3) ...and it is stamped so it can age out" numeric "$(case "$(cat "$admit.reclaim/acquired" 2>/dev/null)" in (''|*[!0-9]*) echo bad ;; (*) echo numeric ;; esac)"
else
  FAIL=$((FAIL+8)); echo "FAIL - (d) _fleet_gate_take does not exist (no gate)"
fi

if have_fn _fleet_release_admit; then
  mk_admit "$admit" "$(date +%s)" "$A_PID"
  _fleet_release_admit "$admit" 2>/dev/null; e1_rc=$?
  check "(e1) release of a FOREIGN owner's admit is a no-op (rc 0)" 0 "$e1_rc"
  check "(e1) ...the foreign admit is still there" present "$([ -e "$admit" ] && echo present || echo gone)"
  check "(e1) ...and still names its owner" "$A_PID" "$(cat "$admit/pid" 2>/dev/null)"
  mk_admit "$admit" "$(date +%s)" "$$"
  _fleet_release_admit "$admit" 2>/dev/null; e2_rc=$?
  check "(e2) release of our OWN admit succeeds" 0 "$e2_rc"
  check "(e2) ...and removes it" gone "$([ -e "$admit" ] && echo present || echo gone)"
  check "(e2) ...and drops the gate" gone "$([ -e "$admit.reclaim" ] && echo present || echo gone)"
else
  FAIL=$((FAIL+6)); echo "FAIL - (e) _fleet_release_admit does not exist"
fi

rm -rf "$admit" "$admit.reclaim"
PRINTF_FAIL=1; _fleet_claim_admit "$admit"; f_rc=$?; PRINTF_FAIL=0
check "(f) fresh claim with a failing pid write -> rc 1 (fails closed)" 1 "$f_rc"
check "(f) ...and no pid-less admit is left behind" gone "$([ -e "$admit" ] && echo present || echo gone)"
rm -rf "$admit" "$admit.reclaim"
_fleet_claim_admit "$admit"; f2_rc=$?
check "(f) control: the same claim without the injected failure -> rc 0" 0 "$f2_rc"
check "(f) control: ...and records this pid" "$$" "$(cat "$admit/pid" 2>/dev/null)"
if have_fn _fleet_gate_take; then
  mk_admit "$admit" "$((NOW - 61))" 999999
  HOOK_FIRED=0; HOOK_MODE=pid-write-fails
  _fleet_steal_stale_admit "$admit" "$((NOW - 61))"; f3_rc=$?
  HOOK_MODE=""; PRINTF_FAIL=0
  check "(f2) reclaim whose pid write fails -> rc 1 (fails closed)" 1 "$f3_rc"
  check "(f2) ...no pid-less admit left behind" gone "$([ -e "$admit" ] && echo present || echo gone)"
  check "(f2) ...gate dropped" gone "$([ -e "$admit.reclaim" ] && echo present || echo gone)"
else
  FAIL=$((FAIL+3)); echo "FAIL - (f2) no gate to exercise"
fi

if have_fn _fleet_release_admit; then
  mk_admit "$admit" "$((NOW - 61))" "$$"
  HOOK_FIRED=0; REL_RC=""; D_RC=""; HOOK_MODE=release-and-claim
  _fleet_steal_stale_admit "$admit" "$((NOW - 61))"; g_rc=$?
  HOOK_MODE=""
  check "(g) the seam fired inside the verify->rename window" 1 "$HOOK_FIRED"
  check "(g) the holder's release was turned away by the gate (rc 1)" 1 "$REL_RC"
  check "(g) D's claim was refused (admit still occupied)" 1 "$D_RC"
  check "(g) C completed its reclaim (rc 0)" 0 "$g_rc"
  check "(g) ...with a FRESH stamp" fresh "$([ "$(cat "$admit/acquired" 2>/dev/null)" -ge "$NOW" ] && echo fresh || echo stale)"
else
  FAIL=$((FAIL+5)); echo "FAIL - (g) no gated release"
fi

if have_fn _fleet_gate_take; then
  mk_admit "$admit" "$((NOW - 61))" 999999
  HOOK_FIRED=0; HOOK_MODE=swap-fresh
  _fleet_steal_stale_admit "$admit" "$((NOW - 61))"; h_rc=$?
  HOOK_MODE=""
  check "(h) seam fired (an ungated actor swapped in a fresh claim)" 1 "$HOOK_FIRED"
  check "(h) C returns 1 (it displaced a live claim, it does not own the lock)" 1 "$h_rc"
  check "(h) the displaced claim is restored with its pid" "$A_PID" "$(cat "$admit/pid" 2>/dev/null)"
  check "(h) ...and its (fresh) stamp" fresh "$([ "$(cat "$admit/acquired" 2>/dev/null)" -ge "$NOW" ] && echo fresh || echo stale)"
else
  FAIL=$((FAIL+4)); echo "FAIL - (h) no gate to exercise"
fi

slots_i="$W/slots-i"; mkdir -p "$slots_i/.admit.reclaim" "$slots_i/.admit.stale.1.2" "$slots_i/.admit.reclaim.broken.1.2"
printf '%s\n' "$NOW" > "$slots_i/.admit.reclaim/acquired"
mkdir -p "$W/ps/proc"; printf '%s\n' '#!/usr/bin/env bash' 'true' > "$W/ps/ps"; chmod +x "$W/ps/ps"
printf '{"five_hour":{"utilization":10},"seven_day":{"utilization":20},"primaries_refreshed_at":%s,"account":"%s"}' "$NOW" "$ACCT" > "$W/c.json"
env -u FLEET_ADMIT_TEST_HOOK FLEET_ADMIT_GATE_STALE_SECS=0 FLEET_CAP_OK= CADENCE_USAGE_LAUNCH= HIMMEL_FLEET_SLOTS="$slots_i" FLEET_PS_CMD="$W/ps/ps" FLEET_PROC="$W/ps/proc" \
  CADENCE_USAGE_CACHE="$W/c.json" CADENCE_USAGE_SKIP_REFRESH=1 CADENCE_USAGE_LEDGER="$W/ledger.jsonl" HIMMEL_FLEET_CAP=4 \
  bash "$SUT" </dev/null >"$W/i.out" 2>"$W/i.err"
if grep -q 'reserved=0 total=0/4' "$W/i.err"; then PASS=$((PASS+1)); echo "ok - (i) dot-prefixed gate/victim dirs are not counted as reservations"
else FAIL=$((FAIL+1)); echo "FAIL - (i) a dot-prefixed lock dir was counted as a fleet reservation"; grep 'FLEET' "$W/i.err" || true; fi
check "(i) the run completes to a PROCEED verdict on stdout" PROCEED "$(cat "$W/i.out")"
printf '%s\n' '#!/usr/bin/env bash' 'echo "bank-preflight: FLEET reserved=0 total=0/4" >&2' 'exit 3' > "$W/dies.sh"
bash "$W/dies.sh" </dev/null >"$W/dies.out" 2>"$W/dies.err"
check "(i) control: census-line-then-die passes the census grep" 1 "$(grep -c 'reserved=0 total=0/4' "$W/dies.err")"
check "(i) control: census-line-then-die yields no PROCEED verdict" "" "$(cat "$W/dies.out")"
check "(i) the run logs no admit-lock age-out (its release took the gate)" 0 "$(grep -c 'could not take the admit-lock gate' "$W/i.err")"

_dflt_vals() { sed -n "s/.*$2:-\\([0-9][0-9.]*\\)}.*/\\1/p" "$1"; }
_dflt_sites() { _dflt_vals "$1" "$2" | grep -c . || true; }
_dflt_distinct() { _dflt_vals "$1" "$2" | sort -u | grep -c . || true; }
_j_shape() {
  echo "$(_dflt_sites "$1" FLEET_ADMIT_RELEASE_ITERS) $(_dflt_sites "$1" FLEET_ADMIT_RETRY_SLEEP) $(_dflt_sites "$1" FLEET_ADMIT_GATE_STALE_SECS) / $(_dflt_distinct "$1" FLEET_ADMIT_RELEASE_ITERS) $(_dflt_distinct "$1" FLEET_ADMIT_RETRY_SLEEP) $(_dflt_distinct "$1" FLEET_ADMIT_GATE_STALE_SECS)"
}
_j_want="1 2 1 / 1 1 1"
check "(j) each knob is declared at the expected sites, with one value each" "$_j_want" "$(_j_shape "$SUT")"
_j_iters="$(_dflt_vals "$SUT" FLEET_ADMIT_RELEASE_ITERS | sort -u)"; _j_sleep="$(_dflt_vals "$SUT" FLEET_ADMIT_RETRY_SLEEP | sort -u)"; _j_gate="$(_dflt_vals "$SUT" FLEET_ADMIT_GATE_STALE_SECS | sort -u)"
check "(j) default ITERS x SLEEP exceeds the default gate-stale age" exceeds "$(awk -v i="$_j_iters" -v s="$_j_sleep" -v g="$_j_gate" 'BEGIN{print (i*s > g) ? "exceeds" : "short"}')"
cp "$SUT" "$W/j-dup.sh"
# shellcheck disable=SC2016 # a literal declaration line appended to the copy
printf '%s\n' ': "${FLEET_ADMIT_RELEASE_ITERS:-160}"' >> "$W/j-dup.sh"
sed 's/FLEET_ADMIT_GATE_STALE_SECS:-5}/FLEET_ADMIT_GATE_STALE_SECS}/' "$SUT" > "$W/j-absent.sh"
check "(j) control: a duplicated default is caught" "2 2 1 / 1 1 1" "$(_j_shape "$W/j-dup.sh")"
check "(j) control: an absent default is caught" "1 2 0 / 1 1 0" "$(_j_shape "$W/j-absent.sh")"

slots_k="$W/slots-k"; mkdir -p "$slots_k/.admit.reclaim" "$W/k"
printf '%s\n' "$(date +%s)" > "$slots_k/.admit.reclaim/acquired"
# shellcheck disable=SC2016 # the stub bodies are literal scripts, expanded when THEY run
printf '%s\n' '#!/usr/bin/env bash' 'c="$(cat "$0.n" 2>/dev/null || echo 0)"; echo $((c+1)) > "$0.n"' \
  '[ "$1" = release-retry ] && [ "$c" -ge 1 ] && rm -rf "$2"' 'exit 0' > "$W/k/hook.sh"
# shellcheck disable=SC2016
printf '%s\n' '#!/usr/bin/env bash' 'c="$(cat "$0.n" 2>/dev/null || echo 0)"; echo $((c+1)) > "$0.n"' '[ "$c" -eq 0 ]' > "$W/k/ps.sh"
chmod +x "$W/k/hook.sh" "$W/k/ps.sh"
env FLEET_ADMIT_TEST_HOOK="$W/k/hook.sh" FLEET_ADMIT_RELEASE_ITERS=2 FLEET_ADMIT_RETRY_SLEEP=0.01 FLEET_ADMIT_GATE_STALE_SECS=3600 FLEET_CAP_OK= CADENCE_USAGE_LAUNCH= \
  HIMMEL_FLEET_SLOTS="$slots_k" FLEET_PS_CMD="$W/k/ps.sh" FLEET_PROC="$W/ps/proc" CADENCE_USAGE_CACHE="$W/c.json" CADENCE_USAGE_SKIP_REFRESH=1 \
  CADENCE_USAGE_LEDGER="$W/ledger.jsonl" HIMMEL_FLEET_CAP=4 bash "$SUT" </dev/null >"$W/k.out" 2>"$W/k.err"
check "(k) the in-lock census failed (precondition)" 1 "$(grep -c 'in-lock fleet census failed' "$W/k.err")"
check "(k) the first release met the busy gate and gave up (precondition)" 1 "$(grep -c 'could not take the admit-lock gate' "$W/k.err")"
check "(k) the final cleanup retried and released the lock" absent "$([ -e "$slots_k/.admit" ] && echo present || echo absent)"

P_STALE=$((NOW - 61))
mk_admit "$admit" "$P_STALE" 999999
rm -rf "$W"/.admit.stale.* 2>/dev/null
D_WON=0; B1_RC=""; HOOK_FIRED=0; HOOK_MODE=paused-holder
_fleet_steal_stale_admit "$admit" "$P_STALE"; l_rc=$?
HOOK_MODE=""; MV_INJECT=""
check "(l) the seam fired (C paused between its verify and its rename)" 1 "$HOOK_FIRED"
check "(l) precondition: B broke C's aged gate and stole the stale admit" 0 "$B1_RC"
check "(l) the resumed C does not own the lock (rc 1)" 1 "$l_rc"
check "(l) D was refused (C's resumed rename opened no window)" 0 "$D_WON"
check "(l) B's live claim is still THE admit" B "$(cat "$admit/who" 2>/dev/null)"
check "(l) no .stale. victim left behind" 0 "$(count_glob "$W"/.admit.stale.*)"
check "(l) no gate left behind" gone "$([ -e "$admit.reclaim" ] && echo present || echo gone)"

gate="$W/.gate-m"
rm -rf "$gate"; B1_RC=""; B_FENCE=""; HOOK_FIRED=0; HOOK_MODE=paused-taker
_fleet_gate_take "$gate"; m_rc=$?
HOOK_MODE=""
check "(m) the seam fired (A paused between its gate mkdir and its fence)" 1 "$HOOK_FIRED"
check "(m) precondition: B broke A's aged gate and holds it" 0 "$B1_RC"
check "(m) A, resumed inside B's gate, does not hold it (rc 1)" 1 "$m_rc"
check "(m) B's fence is the gate's only fence" "1 1" \
  "$([ -n "$B_FENCE" ] && [ -d "$B_FENCE" ] && echo 1 || echo 0) $(count_glob "$gate"/fence.*)"

# shellcheck disable=SC2317
_inject_e_after_break() {
  [ "$1" = "$admit.reclaim" ] || return 0
  MV_INJECT=""; HOOK_FIRED=$((HOOK_FIRED + 1))
  _fleet_steal_stale_admit "$admit" "$P_STALE"; E_RC=$?
  builtin printf '%s\n' E > "$admit/who" 2>/dev/null
  command mv "$admit" victim 2>/dev/null; o_rc=$?
}
P_STALE=$((NOW - 61)); E_RC=""; o_rc=""
mk_admit "$admit" "$P_STALE" 999999
_fleet_gate_take "$admit.reclaim"; o_take=$?; C_FENCE="${_fleet_gate_fence:-}"
o_pwd="$PWD"; o_cd=1
if builtin cd "$C_FENCE" 2>/dev/null; then o_cd=0; fi
builtin printf '%s\n' "$(( $(date +%s) - 10 ))" > "$admit.reclaim/acquired"
HOOK_FIRED=0; MV_INJECT=_inject_e_after_break
_fleet_gate_take "$admit.reclaim"; B1_RC=$?
MV_INJECT=""
builtin cd "$o_pwd" || exit 1
check "(o) precondition: C held the gate with its fence pinned" "0 0" "$o_take $o_cd"
check "(o) the seam fired (E acted between B's gate mv and its rm)" 1 "$HOOK_FIRED"
check "(o) precondition: E stole the stale admit" 0 "$E_RC"
check "(o) C's pre-resolved rename fails (its fence died before the break)" 1 "$([ -n "$o_rc" ] && [ "$o_rc" -ne 0 ] && echo 1 || echo 0)"
check "(o) E's live claim is still THE admit" E "$(cat "$admit/who" 2>/dev/null)"
[ "$B1_RC" = 0 ] && _fleet_gate_drop "$admit.reclaim" "${_fleet_gate_fence:-}"
rm -rf "$admit.reclaim"

# shellcheck disable=SC2317
_inject_late_fence() {
  [ "$1" = "$gate" ] || return 0
  local v
  MV_INJECT=""; HOOK_FIRED=$((HOOK_FIRED + 1))
  for v in "$gate".broken.*; do p_fence="$v/fence.A.1"; done
  mkdir "$p_fence" 2>/dev/null; p_mk=$?
  _fleet_gate_sole "$gate" "$gate/fence.A.1"; p_sole=$?
}
gate="$W/.gate-p"; rm -rf "$gate"; mkdir "$gate"
builtin printf '%s\n' "$(( $(date +%s) - 10 ))" > "$gate/acquired"
p_mk=""; p_sole=""; p_fence=""; HOOK_FIRED=0
MV_INJECT=_inject_late_fence
_fleet_gate_take "$gate"; p_rc=$?; P_FENCE="${_fleet_gate_fence:-}"
MV_INJECT=""
check "(p) the seam fired (A resumed just after B's gate mv)" 1 "$HOOK_FIRED"
check "(p) precondition: A's fence was created in the broken generation" 0 "$p_mk"
check "(p) A's sole-fence check refuses (rc 1)" 1 "$p_sole"
check "(p) B holds a fresh gate, its fence the only one, the victim swept" "0 1 1 0" \
  "$p_rc $([ -n "$P_FENCE" ] && [ -d "$P_FENCE" ] && echo 1 || echo 0) $(count_glob "$gate"/fence.*) $(count_glob "$gate".broken.*)"
[ "$p_rc" = 0 ] && _fleet_gate_drop "$gate" "$P_FENCE"
rm -rf "$gate"

# shellcheck disable=SC2317
_inject_fence_after_mv() {
  [ "$1" = "$gate" ] || return 0
  MV_INJECT=""; HOOK_FIRED=$((HOOK_FIRED + 1))
  mkdir "$gate/fence.A.2" 2>/dev/null; q_mk=$?
}
gate="$W/.gate-q"; rm -rf "$gate"; mkdir "$gate"
builtin printf '%s\n' "$(( $(date +%s) - 10 ))" > "$gate/acquired"
q_mk=""; HOOK_FIRED=0; MV_INJECT=_inject_fence_after_mv
_fleet_gate_take "$gate"; q_rc=$?; Q_FENCE="${_fleet_gate_fence:-}"
MV_INJECT=""
check "(q) the seam fired (A resumed between B's gate mv and its re-mkdir)" 1 "$HOOK_FIRED"
check "(q) A's fence mkdir fails: the gate name is gone" 1 "$([ -n "$q_mk" ] && [ "$q_mk" -ne 0 ] && echo 1 || echo 0)"
check "(q) B holds the fresh gate, its fence the only one" "0 1 1" \
  "$q_rc $([ -n "$Q_FENCE" ] && [ -d "$Q_FENCE" ] && echo 1 || echo 0) $(count_glob "$gate"/fence.*)"
[ "$q_rc" = 0 ] && _fleet_gate_drop "$gate" "$Q_FENCE"

STAMP_INJECT=""; r_succ_rc=""; R_FENCE=""
# shellcheck disable=SC2317
_fleet_admit_stamp_or_fail() {
  local inj="$STAMP_INJECT" rc; STAMP_INJECT=""
  [ "$inj" = fail ] && return 1
  if [ "$inj" = break ]; then
    command mv "$1" "$1.broken.r"; command rm -rf "$1.broken.r"
  fi
  date +%s > "$1/acquired" 2>/dev/null; rc=$?
  if [ "$inj" = break ]; then _fleet_gate_take "$1"; r_succ_rc=$?; R_FENCE="${_fleet_gate_fence:-}"; fi
  return $rc
}
gate="$W/.gate-r"; command rm -rf "$gate"
STAMP_INJECT="break"; _fleet_gate_take "$gate"; r_rc=$?
check "(r) A's take refuses after its stamp fails" 1 "$r_rc"
check "(r) the successor took the gate in the window" 0 "$r_succ_rc"
check "(r) A's cleanup leaves the successor's gate and fence in place" "1 1" \
  "$([ -d "$gate" ] && echo 1 || echo 0) $([ -n "$R_FENCE" ] && [ -d "$R_FENCE" ] && echo 1 || echo 0)"
[ "$r_succ_rc" = 0 ] && _fleet_gate_drop "$gate" "$R_FENCE"
command rm -rf "$gate"
STAMP_INJECT=fail; _fleet_gate_take "$gate"; r_rc=$?
check "(r) a genuine stamp failure refuses and removes A's own gate" "1 0" \
  "$r_rc $([ -e "$gate" ] && echo 1 || echo 0)"
# shellcheck disable=SC1091
. "$W/fns.sh"
rm -rf "$gate"

gate="$admit.reclaim"
s_p1=0; s_p2=0; s_pin=1; s_mv=""; S_RC=""; B1_RC=""
# shellcheck disable=SC2317
_inject_s_pause1() {
  MK_INJECT=""; HOOK_MODE=""; s_p1=1
  _fleet_gate_take "$gate"; B1_RC=$?
  RM_GATE="$gate"; RM_INJECT=_inject_s_taker; MV_INJECT=_inject_s_pause2
}
# shellcheck disable=SC2317
_inject_s_taker() {
  RM_INJECT=""
  mkdir "$gate/fence.T.1" 2>/dev/null && _fleet_gate_sole "$gate" "$gate/fence.T.1"
}
# shellcheck disable=SC2317
_inject_s_pause2() {
  [ "$1" = "$gate" ] || return 0
  local f pin="" here="$PWD"
  MV_INJECT=""; RM_INJECT=""; s_p2=1
  for f in "$gate".broken.*/fence.*; do [ -d "$f" ] && pin="$f"; done
  [ -n "$pin" ] && builtin cd "$pin" && s_pin=0
  _fleet_steal_stale_admit "$admit" "$P_STALE"; S_RC=$?
  builtin printf '%s\n' S > "$admit/who" 2>/dev/null
  [ "$s_pin" = 0 ] && { command mv "$admit" victim 2>/dev/null; s_mv=$?; }
  builtin cd "$here" || exit 1
}
P_STALE=$((NOW - 61))
mk_admit "$admit" "$P_STALE" 999999
mk_gate "$gate" "$((NOW - 10))" 999999; mkdir "$gate/fence.dead.1"
if grep -q '/revoked"' "$W/fns.sh"; then MK_GATE="$gate"; MK_INJECT=_inject_s_pause1; else HOOK_MODE=gen-pause1; fi
_fleet_gate_take "$gate"; s_rc=$?
HOOK_MODE=""; MK_INJECT=""; MK_GATE=""; RM_INJECT=""; RM_GATE=""; MV_INJECT=""
check "(s) both pauses fired" "1 1" "$s_p1 $s_p2"
check "(s) precondition: B2 broke G1 and held G2" 0 "$B1_RC"
check "(s) precondition: a fence of the moved generation was pinned, S stole" "0 0" "$s_pin $S_RC"
check "(s) the pinned rename fails (its fence died before S could steal)" 1 "$([ -n "$s_mv" ] && [ "$s_mv" -ne 0 ] && echo 1 || echo 0)"
check "(s) S's live claim is still THE admit" S "$(cat "$admit/who" 2>/dev/null)"
check "(s) B1 does not hold" 1 "$s_rc"
command rm -rf "$gate" "$gate".broken.* "$admit"

gate="$W/.gate-t"; command rm -rf "$gate" "$gate".broken.*
mk_gate "$gate" "$((NOW - 10))" 999999; mkdir "$gate/fence.dead.1"
RM_FAIL_GATE="$gate"
_fleet_gate_take "$gate"; t_rc=$?
_fleet_gate_take "$gate"; t_rc2=$?
RM_FAIL_GATE=""
check "(t) the break refuses while the old fence survives (rc 1, twice)" "1 1" "$t_rc $t_rc2"
check "(t) the old fence survived (fault injected)" 1 "$(count_glob "$gate"/fence.dead.1 "$gate".broken.*/fence.dead.1)"
_fleet_gate_take "$gate"; t_rc3=$?; T_FENCE="${_fleet_gate_fence:-}"
check "(t) once the fault clears a take holds, no victim left, its fence sole" "0 0 1" \
  "$t_rc3 $(count_glob "$gate".broken.*) $(count_glob "$gate"/fence.*)"
[ "$t_rc3" = 0 ] && _fleet_gate_drop "$gate" "$T_FENCE"
command rm -rf "$gate" "$gate".broken.*

slots_n="$W/slots-n"; rm -rf "$slots_n"
mkdir -p "$slots_n/.admit.stale.1.1" "$slots_n/.admit.reclaim.broken.1.1" "$slots_n/.admit.stale.2.2" \
  "$slots_n/.admit.reclaim.broken.2.2" "$slots_n/.admit.stale.3.3" "$slots_n/HIMMEL-resv"
builtin printf '%s\n' "$((NOW - 7200))" > "$slots_n/.admit.stale.1.1/seen"
builtin printf '%s\n' "$((NOW - 7200))" > "$slots_n/.admit.reclaim.broken.1.1/seen"
builtin printf '%s\n' "$NOW" > "$slots_n/.admit.stale.3.3/seen"
builtin printf '%s\n' "$((NOW + 3600))" > "$slots_n/HIMMEL-resv/expires"
env -u FLEET_ADMIT_TEST_HOOK FLEET_CAP_OK= CADENCE_USAGE_LAUNCH= HIMMEL_FLEET_SLOTS="$slots_n" FLEET_PS_CMD="$W/ps/ps" FLEET_PROC="$W/ps/proc" \
  CADENCE_USAGE_CACHE="$W/c.json" CADENCE_USAGE_SKIP_REFRESH=1 CADENCE_USAGE_LEDGER="$W/ledger.jsonl" HIMMEL_FLEET_CAP=4 \
  bash "$SUT" </dev/null >"$W/n.out" 2>"$W/n.err"
check "(n) the run completes to a PROCEED verdict" PROCEED "$(cat "$W/n.out")"
check "(n) long-seen .admit.stale.* debris is pruned" gone "$([ -e "$slots_n/.admit.stale.1.1" ] && echo present || echo gone)"
check "(n) long-seen .admit.reclaim.broken.* debris is pruned" gone "$([ -e "$slots_n/.admit.reclaim.broken.1.1" ] && echo present || echo gone)"
check "(n) never-seen .admit.stale.* debris is kept and stamped" numeric \
  "$(case "$(cat "$slots_n/.admit.stale.2.2/seen" 2>/dev/null)" in (''|*[!0-9]*) echo bad ;; (*) echo numeric ;; esac)"
check "(n) never-seen .admit.reclaim.broken.* debris is swept by the release's gate take" gone \
  "$([ -e "$slots_n/.admit.reclaim.broken.2.2" ] && echo present || echo gone)"
check "(n) recently-seen debris is kept" present "$([ -e "$slots_n/.admit.stale.3.3" ] && echo present || echo gone)"
check "(n) a live reservation is untouched and counted" "present 1" \
  "$([ -e "$slots_n/HIMMEL-resv" ] && echo present || echo gone) $(grep -c 'reserved=1 total=1/4' "$W/n.err")"

slots_o="$W/slots-o"; rm -rf "$slots_o"
mkdir -p "$slots_o/.admit.stale.1.1" "$slots_o/.admit.stale.2.2"
builtin printf '%s\n' 0000000008 > "$slots_o/.admit.stale.1.1/seen"
builtin printf '%s\n' 000000000000000000000000000001 > "$slots_o/.admit.stale.2.2/seen"
env -u FLEET_ADMIT_TEST_HOOK FLEET_CAP_OK= CADENCE_USAGE_LAUNCH= HIMMEL_FLEET_SLOTS="$slots_o" FLEET_PS_CMD="$W/ps/ps" FLEET_PROC="$W/ps/proc" \
  CADENCE_USAGE_CACHE="$W/c.json" CADENCE_USAGE_SKIP_REFRESH=1 CADENCE_USAGE_LEDGER="$W/ledger.jsonl" HIMMEL_FLEET_CAP=4 \
  bash "$SUT" </dev/null >"$W/o.out" 2>"$W/o.err"
check "(o) the run completes to a PROCEED verdict" PROCEED "$(cat "$W/o.out")"
check "(o) leading-zero stamp raises no arithmetic error" absent "$(if grep -q 'value too great' "$W/o.err"; then echo present; else echo absent; fi)"
check "(o) leading-zero long-seen debris is pruned" gone "$([ -e "$slots_o/.admit.stale.1.1" ] && echo present || echo gone)"
check "(o) overlong stamp is refused: debris kept" present "$([ -e "$slots_o/.admit.stale.2.2" ] && echo present || echo gone)"
check "(o) overlong stamp is re-stamped to a nonempty numeric value within the production bound" bounded \
  "$(case "$(cat "$slots_o/.admit.stale.2.2/seen" 2>/dev/null)" in (''|*[!0-9]*|????????????*) echo unbounded ;; (*) echo bounded ;; esac)"

mk_admit "$admit" "$((NOW - 61))" 999999
MK_LATE="$A_PID"; _fleet_steal_stale_admit "$admit" "$((NOW - 61))"; u_rc=$?; MK_LATE=""
check "(u) late mkdir after the old lock is moved away: another process took it, C does not own it" 1 "$u_rc"
check "(u) ...and the lock still names that process" "$A_PID" "$(cat "$admit/pid" 2>/dev/null)"
mk_admit "$admit" "$((NOW - 61))" 999999
HOOK_FIRED=0; HOOK_MODE=swap-fresh-late
_fleet_steal_stale_admit "$admit" "$((NOW - 61))"; v_rc=$?
HOOK_MODE=""; MK_LATE=""
check "(v) late mkdir while a wrongly moved lock is put back: C does not own it" "1 1" "$HOOK_FIRED $v_rc"
check "(v) ...and the lock still names the process that took it in between" 4242 "$(cat "$admit/pid" 2>/dev/null)"
command rm -rf "$admit" "$admit.reclaim"

# shellcheck source=scripts/lib/testlib-late-mkdir.sh
# shellcheck disable=SC1091
. "$REPO/scripts/lib/testlib-late-mkdir.sh"
sed -n '/^  _fleet_reserve() {$/,/^  }$/p' "$SUT" > "$W/reserve.sh"
check "(w) the reserve function was found" 1 "$(grep -c '^  _fleet_reserve() {$' "$W/reserve.sh")"
# shellcheck disable=SC1091
. "$W/reserve.sh"
mkdir -p "$W/slots-w"
PRINTF_FAIL=1; LANE=native WORKER=race _fleet_reserve "$W/slots-w/RACE-1"; w_rc=$?; PRINTF_FAIL=0
check "(w) a reservation whose number cannot be written is an error, not a missing folder" "3 gone" "$w_rc $([ -e "$W/slots-w/RACE-1" ] && echo present || echo gone)"
race_two() {
  local name="$1" folder="$2" mode="$3" body="$4" pids="" want=1 child bad=0 _
  [ "$mode" = once ] || want=2
  RACE="$W/race-$name-$mode"; mkdir -p "$RACE/slots"
  late_mkdir "$RACE/bin" "$folder" "$mode" || { check "($name) $mode: stand-in mkdir" made missing; return 1; }
  cat > "$RACE/body.sh" <<RACER
D='$RACE' LANE=native WORKER=race
. '$W/fns.sh'
. '$W/reserve.sh'
trap ': > "\$D/done"' EXIT
mkdir() {
  command mkdir "\$@" || return
  [ "\${1##*/}" != '$folder' ] || echo yes >> "\$D/made"
}
hold() {
  echo in >> "\$D/in"
  for _ in \$(seq 300); do
    [ ! -e "\$D/done" ] && [ "\$(wc -l < "\$D/in")" -lt 2 ] || break
    sleep 0.1
  done
}
$body
RACER
  for _ in 1 2; do
    env -u FLEET_ADMIT_TEST_HOOK -u FLEET_LAUNCH_ATTEMPT PATH="$RACE/bin:$PATH" bash "$RACE/body.sh" >> "$RACE/log" 2>&1 & pids="$pids $!"
  done
  for child in $pids; do wait "$child" || bad=$((bad + 1)); done
  check "($name) $mode mkdir: callers met, mkdir said yes, callers that broke" "2 $want 0" "$(count_glob "$RACE"/bin/looked.*) $(grep -c yes "$RACE/made") $bad"
  RACE_IN="$(grep -c in "$RACE/in" 2>/dev/null)" || RACE_IN=0
}
# shellcheck disable=SC2016
for MODE in once late; do
  race_two admit .admit "$MODE" '_fleet_claim_admit "$D/slots/.admit" || exit 0
hold
[ "$(cat "$D/slots/.admit/pid")" = "$$" ] || echo "lost: in" >> "$D/in"'
  check "(x) $MODE mkdir: one of two gets the admission lock and keeps it" 1 "$RACE_IN"
  race_two gate .gate "$MODE" '_fleet_gate_take "$D/slots/.gate" || exit 0
hold'
  check "(y) $MODE mkdir: never two in the gate, and one when only one mkdir said yes" yes \
    "$([ "$RACE_IN" = 1 ] || { [ "$MODE" = late ] && [ "$RACE_IN" = 0 ]; } && echo yes || echo no)"
  race_two reserve RACE-1 "$MODE" '_fleet_reserve "$D/slots/RACE-1"; echo "$?" >> "$D/rcs"'
  check "(z) $MODE mkdir: one of two gets the reservation, the other is a duplicate" "0 2" "$(sort "$RACE/rcs" | xargs)"
done

echo "--- $PASS passed, $FAIL failed ---"
[ "$FAIL" -eq 0 ]
