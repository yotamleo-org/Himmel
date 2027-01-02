#!/usr/bin/env bash
# usage-preflight.sh — the bank guard and the fleet-size cap.
# Pre-run guard for scheduled workers.
#
# Prints ONE verdict token to stdout; diagnostics to stderr; a row to the
# ledger; ALWAYS exits 0. Callers branch on the TOKEN, never the exit code
# — a non-zero exit is indistinguishable from a crash to the cron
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
if type -P jq >/dev/null 2>&1; then jq() { HOME=/dev/null command jq "$@"; }; fi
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
CACHE="${CADENCE_USAGE_CACHE:-${CLAUDE_USAGE_CACHE:-/tmp/claude/statusline-usage-cache.json}}"
LEDGER="${CADENCE_USAGE_LEDGER:-${HOME:-/tmp}/.himmel/cadence-ledger.jsonl}"
case "$LEDGER" in
  */*) LEDGER_DIR=${LEDGER%/*}; [ -n "$LEDGER_DIR" ] || LEDGER_DIR=/ ;;
  *) LEDGER_DIR=. ;;
esac
WORKER="${CADENCE_USAGE_WORKER:-unknown}"
LAUNCH_INTENT="${CADENCE_USAGE_LAUNCH:-}"
LANE="${CADENCE_USAGE_LANE:-${WORKER_SESSION_LANE:-native}}"

is_num() { case "$1" in ''|*[!0-9.]*) return 1 ;; *.*.*) return 1 ;; *[0-9]*) return 0 ;; *) return 1 ;; esac; }
is_int() { case "$1" in ''|*[!0-9]*) return 1 ;; *) return 0 ;; esac; }

_spare_unknown() {
  echo "bank-preflight: fable_spare=unknown left=? reset_in=?h window=? account=? window_binding=? reason=$1"
}

_run_producer() {
  local err
  err="$(bash "$PRODUCER" </dev/null 2>&1 >/dev/null)" || true
  [ -z "$err" ] || printf '%s\n' "$err" | grep '^WARN usage-cache-producer:' >&2 || true
}

_spare_refresh() {
  local now="$1" stamp=""
  [ -z "${CADENCE_USAGE_SKIP_REFRESH:-}" ] && [ -f "$PRODUCER" ] || return 0
  stamp=$(jq -r '.primaries_refreshed_at | if type == "number" then floor else empty end' "$CACHE" 2>/dev/null)
  if is_int "$stamp" && [ $((now - stamp)) -le "$MAX_AGE" ]; then return 0; fi
  CLAUDE_USAGE_CACHE="$CACHE" USAGE_OAUTH_TTL=300 USAGE_PRODUCER_CALLER="bank-preflight/fable-spare" \
    _run_producer
}

_spare_window() {
  awk -v used="$1" -v hours="$2" -v now="$3" -v col="$4" '
    BEGIN { start = now + hours * 3600 - 604800 }
    $col != "-" && $1 >= start && $1 <= now && (!n || $1 < first) { first = $1; from = $col; n = 1 }
    END {
      elapsed = 168 - hours; if (elapsed < 1) elapsed = 1
      rate = used / elapsed
      span = n ? (now - first) / 3600 : 0
      if (n) { trail = (used - from) / (span < 1 ? 1 : span); if (trail > rate) rate = trail }
      printf "%.8f %.4f\n", rate, span
    }'
}

_spare_in_use() {
  local now="$1" account cached stamp fh sd sd_at fu fu_at sd_h fu_h samples rate span fu_rate left fu_left binding=weekly reset verdict=no
  [ -f "$CACHE" ] || { _spare_unknown missing; return; }
  jq -e 'type == "object"' "$CACHE" >/dev/null 2>&1 || { _spare_unknown malformed; return; }
  usage_cache_account_mismatch "$CACHE" && { _spare_unknown account; return; }
  {
    IFS= read -r stamp; IFS= read -r fh; IFS= read -r sd; IFS= read -r sd_at; IFS= read -r fu; IFS= read -r fu_at; IFS= read -r cached
  } < <(jq -r '
    def one: if . == null then "" elif type == "number" then tostring
             elif type == "string" and test("\\A[0-9.]+\\z") then . else "!" end;
    def at: . // "" | tostring | gsub("[^0-9TZ:+.-]"; "");
    ([.model_scoped[]? | objects | select(.display_name == "Fable")][0] // {}) as $f |
    (.primaries_refreshed_at | one), (.five_hour.utilization? | one),
    (.seven_day.utilization? | one), (.seven_day.resets_at? | at),
    ($f.utilization | one), ($f.resets_at | at), (.account | strings)' "$CACHE" 2>/dev/null)
  account=$(current_account_hash)
  [ "$cached" = "$account" ] || { _spare_unknown account; return; }
  is_int "$stamp" && [ "${#stamp}" -le 15 ] || { _spare_unknown stale; return; }
  if [ $((now - 10#$stamp)) -lt 0 ] || [ $((now - 10#$stamp)) -gt "$MAX_AGE" ]; then _spare_unknown stale; return; fi
  is_num "$sd" || { _spare_unknown malformed; return; }
  [ -z "$fh" ] || is_num "$fh" || { _spare_unknown malformed; return; }
  [ -n "$fu" ] || { _spare_unknown no-fable-window; return; }
  is_num "$fu" || { _spare_unknown malformed; return; }
  sd_h=$(reset_hours "$sd_at" "$now"); fu_h=$(reset_hours "$fu_at" "$now")
  [ "$sd_h" != '?' ] && [ "$fu_h" != '?' ] || { _spare_unknown reset; return; }

  samples=$(login_samples "$LEDGER" "$account" $((now - 86400)) fable_used)
  read -r rate span < <(printf '%s\n' "$samples" | _spare_window "$sd" "$sd_h" "$now" 2)
  read -r fu_rate _ < <(printf '%s\n' "$samples" | _spare_window "$fu" "$fu_h" "$now" 3)
  left=$(left_at_reset "$sd" "$rate" "$sd_h")
  fu_left=$(left_at_reset "$fu" "$fu_rate" "$fu_h")
  reset="$sd_h"
  if awk -v a="$fu_left" -v b="$left" 'BEGIN { exit !(a < b) }'; then left="$fu_left"; reset="$fu_h"; binding=fable; fi
  if awk -v left="$left" -v fh="${fh:-0}" -v span="$span" 'BEGIN { exit !(left >= 20 && fh < 80 && span >= 6) }'; then
    verdict=yes
  fi
  printf 'bank-preflight: fable_spare=%s left=%s reset_in=%.0fh window=fable account=%s window_binding=%s\n' \
    "$verdict" "$left" "$reset" "$account" "$binding"
}

_spare_idle() {
  [ -r "$LEDGER" ] || return 0
  _usage_left_reverse "$LEDGER" 2>/dev/null | jq -Rrn --argjson now "$1" --argjson max "$MAX_AGE" \
    --arg cur "$(current_account_hash)" '
    def num: if type == "string" and test("\\A[0-9]+([.][0-9]+)?\\z") then tonumber else null end;
    def epoch: try fromdateiso8601 catch null;
    def tenth: if . < 0 then 0 else . end | . * 10 | round / 10 | tostring | if test("[.]") then . else . + ".0" end;
    ($now - 604800) as $since
    | reduce (label $out | inputs | fromjson? | objects
        | (.ts | epoch) as $t | select($t != null)
        | if $t < $since then break $out else . end
        | (.age | num) as $age
        | select($age != null and $age <= $max and (.seven_day | num) != null
            and ((.account // "") | test("\\A[0-9a-f]{16}\\z")) and .account != $cur)
        | . + {seen: ($t - $age)} | select(.seen >= $since and .seen <= $now)) as $r
      ({}; if has($r.account) then . else .[$r.account] = $r end)
    | .[]
    | {used: (.seven_day | num), at: (.seven_day_reset | epoch)} as $week
    | {used: (.fable_used | num), at: (.fable_reset | epoch)} as $fable
    | select($week.at != null and $week.at > $now)
    | (if $fable.used != null and $fable.at != null and $fable.at > $now and $fable.used > $week.used
       then $fable else $week end) as $b
    | "bank-preflight: fable_spare=idle left<=\(100 - $b.used | tenth) reset_in=\(($b.at - $now) / 3600 | round)h account=\(.account) seen=\(($now - .seen) / 3600 | floor)h"' 2>/dev/null
}

if [ "${1:-}" = "--fable-spare" ]; then
  export LC_ALL=C
  # shellcheck source=scripts/lib/usage-left.sh
  # shellcheck disable=SC1091
  if ! { . "$PREFLIGHT_LIB/usage-left.sh" && . "$PREFLIGHT_LIB/usage-cache-identity.sh"; } 2>/dev/null; then
    _spare_unknown lib; exit 0
  fi
  command -v jq >/dev/null 2>&1 || { _spare_unknown no-jq; exit 0; }
  is_int "$MAX_AGE" || { _spare_unknown max-age; exit 0; }
  if [ -z "${CLAUDE_ACCOUNT_CONFIG:-}" ] && [ -n "${CLAUDE_CONFIG_DIR:-}" ] && [ -r "$CLAUDE_CONFIG_DIR/.claude.json" ]; then
    CLAUDE_ACCOUNT_CONFIG="$CLAUDE_CONFIG_DIR/.claude.json"
  fi
  _spare_now="${CADENCE_USAGE_NOW:-$(date +%s)}"
  is_int "$_spare_now" || { _spare_unknown clock; exit 0; }
  _spare_refresh "$_spare_now"
  [ -n "${CADENCE_USAGE_NOW:-}" ] || _spare_now=$(date +%s)
  _spare_in_use "$_spare_now"
  _spare_idle "$_spare_now"
  exit 0
fi

lift=false
lift_followed=false
emit() {
  local burst_json=""
  [ -d "$LEDGER_DIR" ] || mkdir -p "$LEDGER_DIR" 2>/dev/null
  degraded=false; [ "$usable" -eq 1 ] && degraded=true
  [ "$usable" -eq 0 ] && [ "$1" = BANK-UNKNOWN ] && degraded=true
  _worker_json="$(printf '%s' "$WORKER" | LC_ALL=C tr -c '[:print:]' '?' | sed -e 's/\\/\\\\/g' -e 's/"/\\"/g')"
  _fh_json="${fh:-}"; is_num "$_fh_json" || _fh_json=""
  _sd_json="${sd:-}"; is_num "$_sd_json" || _sd_json=""
  _age_json="${age:-}"; is_int "${_age_json#-}" || _age_json=""
  if [[ ${2:-} =~ ^0*((0|[123456789][0123456789]*)([.][0123456789]+)?)$ ]]; then
    printf -v burst_json ',"burst_base":%s' "${BASH_REMATCH[1]}"
  fi
  printf '{"ts":"%s","worker":"%s","verdict":"%s","five_hour":"%s","seven_day":"%s","age":"%s","degraded":%s,"lift":%s,"lift_followed":%s%s,"account":"%s","seven_day_reset":"%s","fable_used":"%s","fable_reset":"%s"}\n' \
    "$(date -u +%Y-%m-%dT%H:%M:%SZ)" "$_worker_json" "$1" "$_fh_json" "$_sd_json" "$_age_json" "$degraded" "${lift:-false}" "${lift_followed:-false}" "$burst_json" \
    "${_row_account:-?}" "${_row_sd_reset:-}" "${_row_fable_used:-}" "${_row_fable_reset:-}" \
    >> "$LEDGER" 2>/dev/null
  printf '%s\n' "$1"
  exit 0
}
_opt_out_used_up() {
  local account
  account=$(current_account_hash)
  [ -n "$account" ] && jq -e --arg account "$account" --argjson now "$(date +%s)" '
      def num: if type == "number" then . elif type == "string" then (try tonumber catch 0) else 0 end;
      def epoch: if type == "number" then (if . > 0 then . else null end) elif type != "string" then null
        elif test("\\A[0-9]+\\z") then tonumber
        else [try (capture("\\A(?<day>[0-9-]{10})[T ](?<time>[0-9:]{8})([.](?<part>[0-9]+))?(?<sign>Z|[+-])(?<h>[0-9]{2})?:?(?<m>[0-9]{2})?\\z")
          | (.day + "T" + .time + "Z" | fromdateiso8601) + (if (.part // "0" | tonumber) > 0 then 1 else 0 end)
            - ((.h // "0" | tonumber) * 60 + (.m // "0" | tonumber)) * (if .sign == "-" then -60 else 60 end)) catch null][0] end;
      .account == $account and any(.five_hour, .seven_day; type == "object" and (.utilization | num) >= 100
        and ((.resets_at | epoch) as $at | $at == null or $at > $now))' "$CACHE" >/dev/null 2>&1
}
emit_unusable() {
  [ "$opt_out" = true ] || emit "$1"
  lift=true
  if _opt_out_used_up; then
    echo "bank-preflight: the last reading of this account is 100% and its reset is not known to have passed — skipping worker=$WORKER" >&2
    _third_party_fallback_hint
    emit SKIPPED-BANK
  fi
  echo "bank-preflight: warning: no usable reading ($1) — proceeding because the user has opted out of the usage limits, worker=$WORKER" >&2
  emit PROCEED
}
fh=""; sd=""; age=""; usable=0
_row_account="?"; _row_sd_reset=""; _row_fable_used=""; _row_fable_reset=""

opt_out=false
# shellcheck source=usage-lift.sh
# shellcheck disable=SC1091
if { . "$REPO/scripts/lib/usage-lift.sh"; } 2>/dev/null && usage_opt_out; then opt_out=true; fi

_managed_scope=''
_fleet_plain=''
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
  _fleet_plain=1
  _fleet_t3_line=''
  [ -z "${_TIMEOUT_BIN:-}" ] || _fleet_t3_line=$("$_TIMEOUT_BIN" 6 bash "$PREFLIGHT_LIB/../t3/thread-slots.sh" --bucket "$(dirname "$FLEET_LAUNCH_DOC")" 2>/dev/null </dev/null | tail -n 1)
  case "$_fleet_t3_line" in
    'none '*) _fleet_t3_line='slots t3=0 pending=0 ciwait=0 held=0 idle=0' ;;
  esac
  _fleet_t3_n=''; _fleet_t3_p=0; _fleet_t3_c=0; _fleet_t3_h=0
  case "$_fleet_t3_line" in
    'slots t3='*)
      _fleet_t3_n=$(printf '%s\n' "$_fleet_t3_line" | sed -n 's/.* t3=\([0-9]*\) .*/\1/p')
      _fleet_t3_p=$(printf '%s\n' "$_fleet_t3_line" | sed -n 's/.* pending=\([0-9]*\) .*/\1/p')
      _fleet_t3_c=$(printf '%s\n' "$_fleet_t3_line" | sed -n 's/.* ciwait=\([0-9]*\) .*/\1/p')
      _fleet_t3_h=$(printf '%s\n' "$_fleet_t3_line" | sed -n 's/.* held=\([0-9]*\) .*/\1/p')
      is_int "$_fleet_t3_n" && is_int "$_fleet_t3_p" && is_int "$_fleet_t3_c" && is_int "$_fleet_t3_h" || _fleet_t3_n='' ;;
  esac
fi

# shellcheck source=scripts/lib/load-dotenv.sh
# shellcheck disable=SC1091
. "$REPO/scripts/lib/load-dotenv.sh"
if load_policy --root "$(_load_dotenv_primary_for "$REPO")" HIMMEL_FLEET_CAP; then
  FLEET_CAP="${HIMMEL_FLEET_CAP:-4}"
else
  FLEET_CAP=4
fi
is_int "$FLEET_CAP" || FLEET_CAP=4
if [ -n "$_managed_scope" ] && [ "$(printf '%s\n' "$_managed_scope" | jq -r .managed)" = true ]; then
  _managed_target=$(printf '%s\n' "$_managed_scope" | jq -r .target)
  if [ "$FLEET_CAP" -gt "$_managed_target" ] || { [ "$opt_out" = true ] && [ "$((10#$FLEET_CAP))" -gt 0 ]; }; then
    _fleet_cap_source="bank-preflight: cap-source=family-target target=$_managed_target policy-cap=$FLEET_CAP"
    FLEET_CAP="$_managed_target"
  fi
  FLEET_CAP_OK=''
fi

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

_fleet_admit_stamp_or_fail() {
  date +%s > "$1/acquired" 2>/dev/null
}
_fleet_claim_dir() {
  # prim-ok: the winner is the one who creates the pid file, in one step with its number; inline because copies of this program run without prim.sh
  local rc=0
  mkdir "$1" 2>/dev/null || return 1
  ( set -C; { printf '%s\n' "$2" || exit 2; } > "$1/pid" ) 2>/dev/null || rc=$?
  case "$rc" in
    0) ;;
    2) rm -rf "$1" 2>/dev/null ;;
    *) [ -e "$1/pid" ] || [ ! -d "$1" ] || rc=2; rmdir "$1" 2>/dev/null ;;
  esac
  return "$rc"
}
_fleet_admit_hook() {
  [ -n "${FLEET_ADMIT_TEST_HOOK:-}" ] && "$FLEET_ADMIT_TEST_HOOK" "$1" "$2"
  return 0
}
_fleet_gate_take() {
  local gate="$1" held_at victim seen fence rm_pid rm_ticks rm_secs
  if ! mkdir "$gate" 2>/dev/null; then
    held_at="$(cat "$gate/acquired" 2>/dev/null)" || held_at=""
    case "$held_at" in
      ''|*[!0-9]*) date +%s > "$gate/acquired" 2>/dev/null; return 1 ;;
    esac
    [ $(( $(date +%s) - held_at )) -ge "${FLEET_ADMIT_GATE_STALE_SECS:-5}" ] || return 1
    _fleet_admit_hook gate-break "$gate"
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
  _fleet_gate_drop "$gate" "$fence"
  return 1
}
_fleet_gate_sole() {
  local f
  for f in "$1"/fence.*; do
    [ "$f" = "$2" ] || return 1
  done
  [ -d "$2" ]
}
_fleet_gate_drop() {
  [ -n "$2" ] && [ -d "$2" ] && rm -rf "$1" 2>/dev/null
  return 0
}
_fleet_release_admit() {
  local admit="$1" gate="$1.reclaim" iters=0 fence held_at
  while ! _fleet_gate_take "$gate"; do
    iters=$((iters + 1))
    if [ "$iters" -ge "${FLEET_ADMIT_RELEASE_ITERS:-160}" ]; then
      echo "bank-preflight: could not take the admit-lock gate ($gate) to release $admit after $iters tries — leaving it to age out (launches are refused for up to ${FLEET_ADMIT_STALE_SECS:-60}s)" >&2
      return 1
    fi
    _fleet_admit_hook release-retry "$gate"
    sleep "${FLEET_ADMIT_RETRY_SLEEP:-0.05}"
  done
  fence="$_fleet_gate_fence"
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
_fleet_steal_stale_admit_gated() {
  local admit="$1" expected_at="$2" fence="$3" victim stolen_at
  stolen_at="$(cat "$admit/acquired" 2>/dev/null)" || stolen_at=""
  [ "$stolen_at" = "$expected_at" ] || return 1
  if [ -n "${4:-}" ]; then
    [ "$(cat "$admit/pid" 2>/dev/null)" = "$4" ] && _fleet_pid_confirmed_dead "$admit" "$4" || return 1
  fi
  _fleet_admit_hook post-verify "$admit"
  [ -n "$fence" ] || return 1
  victim="$fence/victim"
  mv "$admit" "$victim" 2>/dev/null || return 1
  _fleet_admit_hook post-rename "$admit"
  stolen_at="$(cat "$victim/acquired" 2>/dev/null)" || stolen_at=""
  if [ "$stolen_at" != "$expected_at" ]; then
    if _fleet_claim_dir "$admit" "$(cat "$victim/pid")"; then
      cp -p "$victim/acquired" "$admit/acquired" 2>/dev/null
    fi
    return 1
  fi
  rm -rf "$victim" 2>/dev/null
  if _fleet_claim_dir "$admit" "$$"; then
    if _fleet_admit_stamp_or_fail "$admit"; then
      _fleet_pidns_write "$admit"
      return 0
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
_fleet_claim_admit() {
  local admit="$1" held_at age
  if _fleet_claim_dir "$admit" "$$"; then
    if _fleet_admit_stamp_or_fail "$admit"; then
      _fleet_pidns_write "$admit"
      return 0
    fi
    rm -rf "$admit" 2>/dev/null
    return 1
  fi
  held_at="$(cat "$admit/acquired" 2>/dev/null)" || held_at=""
  case "$held_at" in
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
  _fleet_held_pid="$(cat "$admit/pid" 2>/dev/null)"
  case "$_fleet_held_pid" in
    ''|*[!0-9]*) : ;;
    *) if kill -0 "$_fleet_held_pid" 2>/dev/null; then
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

_fleet_census() {
  local _fc_n=0 _fc_native=0 _fc_claudex=0 _fc_openrouter=0 _fc_names="" _fc_raw
  if [ -n "${FLEET_PS_CMD:-}" ]; then
    _fleet_ps_cmd="$FLEET_PS_CMD"
    _fc_raw="$("$FLEET_PS_CMD" 2>&1)"
  else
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
    _fleet_name=""
    _fleet_cmdline_name "$_fleet_pid"
    case $? in
      0) _fleet_name="$_fleet_argv_name" ;;
      1) _fleet_name="$(printf '%s\n' "$_fleet_rest" | grep -oE -- '-n[[:space:]]+(HIMMEL|LUNA)-[^[:space:]]*' | head -1 | awk '{print $2}')" ;;
    esac
    case "$_fleet_name" in *[[:cntrl:]]*) _fleet_name="" ;; esac
    [ -n "$_fleet_name" ] && _fc_names="$_fc_names
$_fleet_name"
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
    now=$(date +%s)
    grace="${FLEET_RECLAIM_GRACE_SECS:-60}"
    case "$grace" in ''|*[!0-9]*|??????????*) grace=60 ;; esac
    seen="$(cat "${dir}dead_seen" 2>/dev/null)" || seen=""
    case "$seen" in
      ''|*[!0-9]*|????????????*) printf '%s\n' "$now" > "${dir}dead_seen" 2>/dev/null; seen=$now ;;
    esac
    if [ $((now - 10#$seen)) -ge $((10#$grace)) ] &&
       ! { [ -n "$name" ] && printf '%s\n' "$_fleet_live_names" | grep -xF "$name" >/dev/null; } &&
       ! { [ -n "$sname" ] && printf '%s\n' "$_fleet_live_names" | grep -xF "$sname" >/dev/null; }; then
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
  if [ "${FLEET_CAP_OK:-}" = "1" ]; then
    echo "bank-preflight: FLEET_CAP_OK bypass in effect (launching shell only) — proceeding despite the failed census" >&2
  elif [ "$LAUNCH_INTENT" = "1" ]; then
    emit SKIPPED-FLEET
  else
    echo "bank-preflight: not a declared launch (CADENCE_USAGE_LAUNCH unset) — reporting only, not refusing" >&2
  fi
fi

SLOTS="${HIMMEL_FLEET_SLOTS:-${XDG_RUNTIME_DIR:-/tmp}/himmel-fleet-$(id -u)}"
if [ -n "${_managed_target:-}" ]; then
  if ! SLOTS=$(printf '%s\n' "$_managed_scope" | jq -er .slots) && [ "$LAUNCH_INTENT" = 1 ]; then emit SKIPPED-FLEET; fi
fi
mkdir -p "$SLOTS" 2>/dev/null

fleet_reserved=0
fleet_api_reserved=0
fleet_legacy_api_reserved=0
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
  if ! _fleet_census; then
    echo "bank-preflight: in-lock fleet census failed ('$_fleet_ps_cmd' exited $_fleet_ps_rc) — cannot verify the fleet is under cap; refusing rather than admit on a stale pre-lock snapshot" >&2
    if _fleet_release_admit "$SLOTS/.admit"; then _fleet_admitted=0; fi
    if [ "${FLEET_CAP_OK:-}" = "1" ]; then
      echo "bank-preflight: FLEET_CAP_OK bypass in effect (launching shell only) — proceeding despite the failed in-lock census" >&2
    elif [ "$LAUNCH_INTENT" = "1" ]; then
      emit SKIPPED-FLEET
    else
      echo "bank-preflight: not a declared launch (CADENCE_USAGE_LAUNCH unset) — reporting only, not refusing" >&2
    fi
  fi
  if [ "$_fleet_admitted" -eq 1 ]; then
    _fleet_now=$(date +%s)
    for _fleet_debris in "$SLOTS"/.admit.stale.* "$SLOTS"/.admit.reclaim.broken.*; do
      [ -d "$_fleet_debris" ] || continue
      _fleet_debris_seen="$(cat "$_fleet_debris/seen" 2>/dev/null)" || _fleet_debris_seen=""
      case "$_fleet_debris_seen" in
        ''|*[!0-9]*|????????????*) printf '%s\n' "$_fleet_now" > "$_fleet_debris/seen" 2>/dev/null; continue ;;
      esac
      [ $((_fleet_now - 10#$_fleet_debris_seen)) -ge "${FLEET_ADMIT_DEBRIS_SECS:-600}" ] && rm -rf "$_fleet_debris" 2>/dev/null
    done
    for _fleet_resv in "$SLOTS"/*/; do
      [ -d "$_fleet_resv" ] || continue
      _fleet_resv_name="${_fleet_resv%/}"
      _fleet_resv_name="${_fleet_resv_name##*/}"
      [ "$_fleet_resv_name" = .admit ] && continue
      if [ -e "${_fleet_resv}managed.json" ]; then
        _managed_name=$(cat "${_fleet_resv}name" 2>/dev/null) || _managed_name=''
        if [ -n "$_managed_name" ] && printf '%s\n' "$_fleet_live_names" | grep -qxF "$_managed_name"; then continue; fi
        fleet_reserved=$((fleet_reserved + 1))
        if [ "$(cat "${_fleet_resv}lane" 2>/dev/null)" = api ]; then fleet_api_reserved=$((fleet_api_reserved + 1)); fi
        continue
      fi
      _fleet_resv_expires="$(cat "${_fleet_resv}expires" 2>/dev/null)"
      case "$_fleet_resv_expires" in
        ''|*[!0-9]*) rm -rf "$_fleet_resv" 2>/dev/null; continue ;;
      esac
      if [ "$_fleet_now" -ge "$_fleet_resv_expires" ]; then
        rm -rf "$_fleet_resv" 2>/dev/null
        continue
      fi
      _fleet_resv_sname=""
      if [ -f "${_fleet_resv}name" ] &&
         IFS= read -r -d '' _fleet_resv_sname <"${_fleet_resv}name" 2>/dev/null; then
        _fleet_resv_sname=""
      fi
      _fleet_resv_sname="${_fleet_resv_sname%$'\n'}"
      case "$_fleet_resv_sname" in *[[:cntrl:]]*) _fleet_resv_sname="" ;; esac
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

if [ "$_fleet_admitted" -eq 1 ] && [ "$(cat "$SLOTS/.admit/pid" 2>/dev/null)" != "$$" ]; then
  echo "bank-preflight: the fleet admission lock ($SLOTS/.admit) was reclaimed while this preflight held it — refusing to decide on a stale census" >&2
  _fleet_admitted=0
  _fleet_lock_lost=1
fi

_fleet_words=''; _fleet_total=$fleet_n
if [ "${_fleet_plain:-}" = 1 ]; then
  _fleet_mode='?'; _fleet_occ=''
  if [ -n "${_managed_target:-}" ]; then
    _fleet_mode=$(printf '%s\n' "$_managed_scope" | jq -r .mode)
    _fleet_occ=$(printf '%s\n' "$_managed_scope" | jq -r .occupied)
  elif [ -z "$_fleet_read_why" ]; then
    _fleet_mode=unmanaged
  fi
  if [ -z "$_fleet_t3_n" ]; then
    _fleet_words="t3=? mode=$_fleet_mode "
  else
    _fleet_total=$((fleet_n + _fleet_t3_n + _fleet_t3_p))
    _fleet_words="t3=$_fleet_t3_n pending=$_fleet_t3_p ciwait=$_fleet_t3_c held=$_fleet_t3_h mode=$_fleet_mode "
    if [ -n "${_managed_target:-}" ]; then
      if is_int "$_fleet_occ"; then
        _fleet_occ=$((_fleet_occ + _fleet_t3_n + _fleet_t3_p))
        _fleet_slack_a=$((10#$FLEET_CAP - _fleet_total));_fleet_slack_b=$((_managed_target - _fleet_occ))
        [ "$_fleet_slack_a" -le "$_fleet_slack_b" ] || _fleet_slack_a=$_fleet_slack_b
        _fleet_words="${_fleet_words}occupied=$_fleet_occ/$_managed_target slack=$_fleet_slack_a "
      fi
    elif [ "$_fleet_mode" = unmanaged ]; then
      _fleet_words="${_fleet_words}slack=$((10#$FLEET_CAP - _fleet_total)) "
    fi
  fi
fi
echo "bank-preflight: FLEET native=$fleet_native claudex=$fleet_claudex openrouter=$fleet_openrouter reserved=$fleet_reserved ${_fleet_words}total=$_fleet_total/$FLEET_CAP" >&2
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
elif { [ "$LANE" != api ] || [ -n "${_managed_target:-}" ]; } && [ "$fleet_n" -ge "$FLEET_CAP" ] &&
     { [ "$opt_out" != true ] || [ -n "${_managed_target:-}" ] || [ "$((10#$FLEET_CAP))" -eq 0 ]; }; then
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
  _fleet_reserve() {
    local dir="$1" rc=0
    _fleet_claim_dir "$dir" "${CADENCE_USAGE_CALLER_PID:-$$}" || rc=$?
    [ "$rc" -ne 2 ] || return 3
    if [ "$rc" -eq 0 ]; then
      if printf '%s\n' "$(( $(date +%s) + ${FLEET_RESERVE_TTL:-1800} ))" > "$dir/expires" 2>/dev/null &&
         printf '%s\n' "$LANE" > "$dir/lane" 2>/dev/null; then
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
        return 0
      fi
      rm -rf "$dir" 2>/dev/null
      return 3
    fi
    [ -e "$dir" ] && return 2
    return 1
  }
  # shellcheck source=scripts/lib/fleet-reservation-key.sh
  . "$(dirname "$0")/fleet-reservation-key.sh" 2>/dev/null || {
    echo "bank-preflight: cannot source $(dirname "$0")/fleet-reservation-key.sh — refusing rather than launch without a countable reservation" >&2
    _fleet_release_admit "$SLOTS/.admit"
    emit SKIPPED-FLEET
  }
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
      echo "bank-preflight: could not create a fleet reservation directory for worker=$WORKER even under a hashed key — refusing rather than proceed without a reservation" >&2
      _fleet_release_admit "$SLOTS/.admit"
      emit SKIPPED-FLEET
      ;;
  esac
fi
if [ "$_fleet_admitted" -eq 1 ]; then
  _fleet_release_admit "$SLOTS/.admit"
fi
_fleet_admit_hook admission-complete "$SLOTS"

if [ "$LANE" = api ]; then
  _api_verdict="$(HIMMEL_API_CREDIT_FORMAT=bank node "$REPO/scripts/lib/api-credit-state.mjs" status)" || _api_verdict=BANK-UNKNOWN
  case "$_api_verdict" in
    PROCEED|SKIPPED-BANK|BANK-STALE|BANK-UNKNOWN) emit "$_api_verdict" ;;
    *) emit BANK-UNKNOWN ;;
  esac
fi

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

_agy_group_of_bank() {
  case "$1" in
    antigravity-gemini) echo "Gemini Models" ;;
    antigravity-third-party) echo "Claude and GPT models" ;;
    *) return 1 ;;
  esac
}

_third_party_fallback_hint() {
  local lane_ids lane out group
  command -v jq >/dev/null 2>&1 || return 0
  lane_ids="$(jq -r '.lanes[]? | select(.class == "t3-thread" and any(.models[]?; .quota.bank == "antigravity-third-party")) | .id' "$REPO/scripts/lanes/lanes.json" 2>/dev/null)" || return 0
  [ -n "$lane_ids" ] || return 0
  group="$(_agy_group_of_bank antigravity-third-party)" || return 0
  out="$(GEMINI_QUOTA_GROUP="$group" bash "$PREFLIGHT_LIB/gemini-quota-probe.sh" 2>/dev/null)" || return 0
  case "$(printf '%s\n' "$out" | tail -n 1)" in THIRD-PARTY-ADMIT) ;; *) return 0 ;; esac
  for lane in $lane_ids; do
    echo "bank-preflight: THIRD-PARTY-ADMIT: lane $lane (antigravity-third-party pool, $group) has headroom while the Claude bank refuses — worker=$WORKER" >&2
  done
}

if [ "$LANE" = antigravity-t3 ] || [ "$LANE" = antigravity-t3-design ] || [ "$LANE" = antigravity-t3-creative ] || [ "$LANE" = antigravity-t3-chief ]; then
  _agy_bank=""
  if command -v jq >/dev/null 2>&1; then
    _agy_bank="$(jq -r --arg m "${CADENCE_USAGE_MODEL:-}" '.lanes[] | select(.id == "antigravity-t3") | .models[]? | select(.id == $m) | .quota.bank // empty' "$REPO/scripts/lanes/lanes.json" 2>/dev/null)" || _agy_bank=""
  fi
  _agy_group="$(_agy_group_of_bank "$_agy_bank")" || {
    echo "bank-preflight: antigravity-t3 model '${CADENCE_USAGE_MODEL:-}' has no quota pool in lanes.json — refusing worker=$WORKER" >&2
    emit SKIPPED-BANK
  }
  _agy_out="$(GEMINI_QUOTA_GROUP="$_agy_group" bash "$PREFLIGHT_LIB/gemini-quota-probe.sh" 2>/dev/null)"
  _agy_rc=$?
  echo "bank-preflight: $LANE pool=$_agy_bank model=$CADENCE_USAGE_MODEL: $(printf '%s\n' "$_agy_out" | tail -n 1) — worker=$WORKER" >&2
  case "$_agy_rc" in
    0) emit PROCEED ;;
    *) emit SKIPPED-BANK ;;
  esac
fi

if [ "$LANE" = claudex ]; then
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
      if [ "$opt_out" = true ]; then
        lift=true
        echo "bank-preflight: warning: claudex lane state unknown — proceeding because the user has opted out of the usage limits, worker=$WORKER" >&2
        emit PROCEED
      fi
      echo "bank-preflight: claudex lane state unmeasurable/unknown (codex-bank-probe failure or stale cache: run bun $REPO/scripts/lanes/codex-usage-probe.ts) — refusing worker=$WORKER" >&2
      emit BANK-UNKNOWN
      ;;
  esac
fi

if [ "$opt_out" = true ] && [ "$MAX_PCT" != 100 ]; then
  printf "bank-preflight: the user's usage opt-out wins over CADENCE_USAGE_MAX_PCT=%q — only 100%% of the current account refuses\n" "$MAX_PCT" >&2
  MAX_PCT=100
fi
is_num "$MAX_PCT" || { echo "bank-preflight: invalid CADENCE_USAGE_MAX_PCT '$MAX_PCT'" >&2; emit BANK-UNKNOWN; }
is_int "$MAX_AGE" || { echo "bank-preflight: invalid CADENCE_USAGE_MAX_AGE '$MAX_AGE'" >&2; [ "$opt_out" = true ] || emit BANK-UNKNOWN; }

_id_lib="$REPO/scripts/lib/usage-cache-identity.sh"
# shellcheck source=usage-cache-identity.sh
# shellcheck disable=SC1090,SC1091
{ [ -r "$_id_lib" ] && . "$_id_lib"; } 2>/dev/null || usage_cache_account_mismatch() { return 0; }
if [ -z "${CLAUDE_ACCOUNT_CONFIG:-}" ] && [ -n "${CLAUDE_CONFIG_DIR:-}" ] && [ -r "$CLAUDE_CONFIG_DIR/.claude.json" ]; then
  CLAUDE_ACCOUNT_CONFIG="$CLAUDE_CONFIG_DIR/.claude.json"
  export CLAUDE_ACCOUNT_CONFIG
fi

if [ -z "${CADENCE_USAGE_SKIP_REFRESH:-}" ] && [ -f "$PRODUCER" ]; then
  _force="${USAGE_FORCE_REFRESH:-}"
  if [ -f "$CACHE" ] && [ -n "$(current_account_hash 2>/dev/null)" ] && usage_cache_account_mismatch "$CACHE"; then
    _force=1
  fi
  CLAUDE_USAGE_CACHE="$CACHE" USAGE_OAUTH_TTL=0 USAGE_FORCE_REFRESH="$_force" USAGE_PRODUCER_CALLER="bank-preflight/${WORKER:-unknown}" \
    _run_producer
fi

command -v jq >/dev/null 2>&1 || { echo "bank-preflight: jq missing" >&2; emit BANK-UNKNOWN; }
[ -f "$CACHE" ] || { echo "bank-preflight: no cache at $CACHE" >&2; emit_unusable BANK-UNKNOWN; }

{
  IFS= read -r fh
  IFS= read -r sd
  IFS= read -r xu
  IFS= read -r stamp
  IFS= read -r _read_account
  IFS= read -r _read_sd_reset
  IFS= read -r _read_fable_used
  IFS= read -r _read_fable_reset
} < <(jq -r '
  def iso: if type == "number" then floor | todateiso8601
    elif type == "string" and test("\\A[0-9]+\\z") then tonumber | todateiso8601
    elif type == "string" then sub("\\.[0-9]+"; "") | sub("\\+00:00$"; "Z") | try (fromdateiso8601 | todateiso8601) catch ""
    else "" end;
  def one: if type == "number" then tostring
           elif type == "string" and test("\\A[0-9.]+\\z") then .
           else "!" end;
  (.five_hour.utilization | if . == null then "" else one end),
  (.seven_day.utilization | if . == null then "" else one end),
  (.extra_usage.utilization | if . == null then "" else one end),
  (.primaries_refreshed_at | if . == null then "" else one end),
  (.account | if type == "string" and test("\\A[0-9a-f]{16}\\z") then . else "?" end),
  (.seven_day.resets_at? | iso),
  (([.model_scoped[]? | objects | select(.display_name == "Fable")][0] // {}) as $f |
    ($f.utilization | if type == "number" then tostring else "" end), ($f.resets_at | iso))
  ' "$CACHE" 2>/dev/null)
fh=${fh%$'\r'}; sd=${sd%$'\r'}; xu=${xu%$'\r'}; stamp=${stamp%$'\r'}

usable=0
is_num "$fh" && usable=$((usable+1))
is_num "$sd" && usable=$((usable+1))
[ "$usable" -gt 0 ] || { echo "bank-preflight: no usable primary" >&2; emit_unusable BANK-UNKNOWN; }
if { [ -n "$fh" ] && ! is_num "$fh"; } || { [ -n "$sd" ] && ! is_num "$sd"; }; then
  echo "bank-preflight: malformed primary" >&2; emit_unusable BANK-UNKNOWN
fi

if usage_cache_account_mismatch "$CACHE" || [ "$_read_account" != "$(current_account_hash)" ]; then
  echo "bank-preflight: usage cache account does not match the current session" >&2; emit_unusable BANK-UNKNOWN
fi
_row_account="${_read_account:-?}"; _row_sd_reset="${_read_sd_reset:-}"
_row_fable_used="${_read_fable_used:-}"; _row_fable_reset="${_read_fable_reset:-}"

is_int "$MAX_AGE" || emit_unusable BANK-UNKNOWN
is_int "$stamp" || { echo "bank-preflight: no usable primaries_refreshed_at" >&2; emit_unusable BANK-STALE; }
[ "${#stamp}" -le 15 ] || { echo "bank-preflight: oversized primaries_refreshed_at" >&2; emit_unusable BANK-STALE; }
stamp=$((10#$stamp))
age=$(( $(date +%s) - stamp ))
if [ "$age" -lt 0 ] || [ "$age" -gt "$MAX_AGE" ]; then
  echo "bank-preflight: primaries ${age}s old (max ${MAX_AGE})" >&2
  emit_unusable BANK-STALE
fi

[ "$usable" -eq 2 ] || echo "bank-preflight: degraded — one primary unusable" >&2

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
  _line="$(printf '%s\n' "$_out" | grep -E '^claudex ' | head -1)"
  _c5="$(printf '%s\n' "$_line" | sed -n 's/.*5h used=\([0-9][0-9.]*\)%.*/\1/p')"
  _cw="$(printf '%s\n' "$_line" | sed -n 's/.*weekly used=\([0-9][0-9.]*\)%.*/\1/p')"
  if [ -n "$_c5" ] || [ -n "$_cw" ]; then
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
lift=false lift_followed=false
# shellcheck source=usage-lift.sh
# shellcheck disable=SC1091
if { . "$REPO/scripts/lib/usage-lift.sh"; } 2>/dev/null && usage_lift_valid "$CACHE"; then
  lift=true
  [ "${USAGE_LIFT_FOLLOWED:-false}" = true ] && lift_followed=true
  if [ "$USAGE_LIFT_STANDING" = true ] && [ -z "${CADENCE_USAGE_MAX_PCT:-}" ]; then MAX_PCT=100; fi
fi
over_fh=false; over_sd=false
over "$fh" && over_fh=true
if [ "$lift" = true ]; then
  is_num "$sd" && awk -v a="$sd" 'BEGIN{exit !(a>=100)}' && over_sd=true
else
  over "$sd" && over_sd=true
fi
if [ "$opt_out" = true ]; then
  over_sd=false
  if _opt_out_used_up; then over_fh=true; else over_fh=false; fi
fi
if [ "$over_fh" = true ] || [ "$over_sd" = true ]; then
  echo "bank-preflight: at/over ${MAX_PCT}% — skipping worker=$WORKER" >&2
  _third_party_fallback_hint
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
  _burst_base="$(awk -v lo="$((_burst_now - 3600))" -v hi="$_burst_now" -v who="$_row_account" \
    '$1 ~ /^[0-9]+$/ && $2 ~ /^[0-9]+(\.[0-9]+)?$/ && $1 >= lo && $1 <= hi && (NF < 3 || $3 == who) { if (m == "" || $2 + 0 < m + 0) m = $2 } END { print m }' "$_burst_file" 2>/dev/null)"
  {
    awk -v lo="$((_burst_now - 3600))" -v hi="$_burst_now" \
      '$1 ~ /^[0-9]+$/ && $2 ~ /^[0-9]+(\.[0-9]+)?$/ && $1 >= lo && $1 <= hi' "$_burst_file" 2>/dev/null
    printf '%s %s %s\n' "$_burst_now" "$sd" "$_row_account"
  } | { . "$REPO/scripts/lib/prim.sh" && atomic_write "$_burst_file"; } 2>/dev/null || true
  if [ "$_burst_cap" != off ] && ! is_num "$fh" && [ -n "$_burst_base" ] &&
     awk -v a="$sd" -v b="$_burst_base" -v c="$_burst_cap" 'BEGIN{exit !(a-b>c)}'; then
    if [ "$lift" = true ]; then
      echo "bank-preflight: warning: seven_day rose ${_burst_base}% to ${sd}% within the hour with no five_hour reading, over the CADENCE_USAGE_BURST_CAP of ${_burst_cap} points — proceeding because usage-lift is active for worker=$WORKER" >&2
    else
      echo "bank-preflight: seven_day rose ${_burst_base}% to ${sd}% within the hour with no five_hour reading, over the CADENCE_USAGE_BURST_CAP of ${_burst_cap} points — skipping worker=$WORKER" >&2
      _third_party_fallback_hint
      emit SKIPPED-BANK "$_burst_base"
    fi
  fi
fi
emit PROCEED
