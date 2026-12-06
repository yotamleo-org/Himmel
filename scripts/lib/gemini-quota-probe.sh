#!/usr/bin/env bash
# gemini-quota-probe.sh — is the Gemini quota group (Antigravity lane) empty?
# headless-gemini-ok: /usage runs no agent turn and spends no quota
#   gemini-quota-probe.sh                 probe `agy -p "/usage" --output-format json`
#   gemini-quota-probe.sh --record "<line>"
#                                         backstop: parse "Individual quota
#                                         reached ... Resets in 3h26m16s" from a
#                                         thread's output and mark the group empty
#                                         until the reset
#
# All Gemini models on Antigravity (Neon, Carbon, Hydrogen, and legacy
# Orchestrators; Argon and 3.8 Flash were retired from consumer Antigravity on
# 2026-12-01) share ONE group with a weekly and a 5-hour bucket, so this keys
# on the group. The Claude and GPT models of the plan (Opus 5.5, Sonnet 5.5) are a
# second group with its own two buckets: GEMINI_QUOTA_GROUP="Claude and GPT models"
# probes it, prints THIRD-PARTY-* in place of GEMINI-*, and its backstop line is
# "Third-party quota reached ... Resets in".
#
# Prints one line per bucket (`bucket=<id> remaining_fraction=<f> reset_time=<iso>
# state=ok|empty`), then ONE verdict token, and exits:
#   0  GEMINI-ADMIT                  every bucket has quota, or its window has reset
#   1  GEMINI-EMPTY until=<iso>      a bucket is empty (or a recorded cap is live)
#   2  GEMINI-UNKNOWN reason=<why>   agy missing, unreadable JSON, probe timed out
# A caller that cannot tell must treat 2 like 1: refusing is the default.
# `--record` is the one exception: a successful write prints GEMINI-EMPTY and
# exits 0, which records a cap and is not an admission. It keeps the later of the
# new and any live recorded deadline.
#
# A bucket is empty when remaining_fraction <= GEMINI_QUOTA_FLOOR (default 0.02)
# AND its reset_time is in the future; an epoch reset means no window is running.
#
# Env: GEMINI_QUOTA_AGY (agy binary, default agy), GEMINI_QUOTA_TIMEOUT (seconds,
# default 20), GEMINI_QUOTA_FLOOR, GEMINI_QUOTA_GROUP ("Gemini Models" default, or
# "Claude and GPT models"), GEMINI_QUOTA_STATE_FILE (backstop; default
# ~/.himmel/gemini-quota-empty-until; the Claude and GPT group appends
# .third-party). Test seam: GEMINI_QUOTA_NOW (the clock, epoch seconds), honoured
# only when GEMINI_QUOTA_TEST_MODE=1; without the marker the real clock is used.
set -uo pipefail

if [ "${GEMINI_QUOTA_TEST_MODE:-}" != 1 ]; then
    unset GEMINI_QUOTA_NOW
fi

AGY="${GEMINI_QUOTA_AGY:-agy}"
TMO="${GEMINI_QUOTA_TIMEOUT:-20}"
FLOOR="${GEMINI_QUOTA_FLOOR:-0.02}"
GROUP="${GEMINI_QUOTA_GROUP:-Gemini Models}"
case "$GROUP" in
    "Gemini Models") P=GEMINI; QUOTA_LINE='Individual quota reached'; STATE_SUFFIX= ;;
    "Claude and GPT models") P=THIRD-PARTY; QUOTA_LINE='Third-party quota reached'; STATE_SUFFIX=.third-party ;;
    *) echo "GEMINI-UNKNOWN reason=bad-group"; exit 2 ;;
esac
STATE="${GEMINI_QUOTA_STATE_FILE:-$HOME/.himmel/gemini-quota-empty-until}$STATE_SUFFIX"
NOW="${GEMINI_QUOTA_NOW:-$(date +%s)}"

unknown() { echo "$P-UNKNOWN reason=$1"; exit 2; }
iso() { jq -nr --argjson e "$1" '$e | todate'; }

command -v jq >/dev/null 2>&1 || unknown "jq-missing"
case "$FLOOR$TMO$NOW" in *[!0-9.]*) unknown "bad-env" ;; esac

if [ "${1:-}" = "--record" ]; then
    line="${2:-}"
    re="$QUOTA_LINE"'.*Resets in[[:space:]]+(([0-9]+)d)?(([0-9]+)h)?(([0-9]+)m)?(([0-9]+)s)?'
    [[ "$line" =~ $re ]] || unknown "not-the-quota-line"
    d="${BASH_REMATCH[2]}"; h="${BASH_REMATCH[4]}"; m="${BASH_REMATCH[6]}"; s="${BASH_REMATCH[8]}"
    [ -n "$d$h$m$s" ] || unknown "no-duration"
    until_epoch=$((NOW + 10#${d:-0} * 86400 + 10#${h:-0} * 3600 + 10#${m:-0} * 60 + 10#${s:-0}))
    # shellcheck source=scripts/lib/prim.sh
    . "$(dirname "${BASH_SOURCE[0]}")/prim.sh" || unknown "prim-missing"
    # shellcheck disable=SC2329
    record_deadline() {
        local old
        old="$(head -n1 "$STATE" 2>/dev/null)"
        case "$old" in ''|*[!0-9]*) ;; *) [ "$old" -gt "$until_epoch" ] && until_epoch="$old" ;; esac
        printf '%s\n' "$until_epoch" | atomic_write "$STATE" || return 1
        echo "$P-EMPTY until=$(iso "$until_epoch")"
    }
    mkdir -p "$(dirname "$STATE")" 2>/dev/null || unknown "state-unwritable"
    with_lock "$STATE.lock" record_deadline || unknown "state-unwritable"
    exit 0
fi

if [ -r "$STATE" ]; then
    rec="$(head -n1 "$STATE" 2>/dev/null)"
    case "$rec" in ''|*[!0-9]*) ;; *)
        if [ "$rec" -gt "$NOW" ]; then echo "$P-EMPTY until=$(iso "$rec") source=output-line"; exit 1; fi ;;
    esac
fi

# shellcheck source=scripts/lib/timeout-bin.sh
. "$(dirname "${BASH_SOURCE[0]}")/timeout-bin.sh" 2>/dev/null
[ -n "${_TIMEOUT_BIN:-}" ] || unknown "no-timeout-binary"
command -v "$AGY" >/dev/null 2>&1 || unknown "agy-missing"

raw="$("$_TIMEOUT_BIN" -k 2 "$TMO" "$AGY" -p "/usage" --output-format json 2>/dev/null)" \
    || unknown "probe-failed-or-timed-out"

rows="$(jq -r --argjson now "$NOW" --argjson floor "$FLOOR" --arg group "$GROUP" '
  if .status != "SUCCESS" then error("status")
  else [.command.data.groups[]? | select(.name == $group) | .buckets[]?] as $b
  | if ($b | length) == 0 then error("no-buckets") else $b[] end
  | (.remaining_fraction | if type == "number" then . else error("fraction") end) as $f
  | (try (.reset_time | sub("\\.[0-9]+"; "") | fromdateiso8601) catch null) as $r0
  | (if $r0 == null and $f <= $floor then error("reset_time") else ($r0 // 0) end) as $r
  | [.id, $f, .reset_time, $r, (if $f <= $floor and $r > $now then "empty" else "ok" end)] | @tsv
  end' <<<"$raw" 2>/dev/null)" || unknown "unreadable-usage-json"
[ -n "$rows" ] || unknown "unreadable-usage-json"

empty_until=0
while IFS=$'\t' read -r id f reset r st; do
    echo "bucket=$id remaining_fraction=$f reset_time=$reset state=$st"
    [ "$st" = "empty" ] && [ "$r" -gt "$empty_until" ] && empty_until="$r"
done <<<"$rows"

if [ "$empty_until" -gt 0 ]; then echo "$P-EMPTY until=$(iso "$empty_until")"; exit 1; fi
echo "$P-ADMIT"
