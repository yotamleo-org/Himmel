#!/usr/bin/env bash
# gemini-quota-probe.sh — is the Gemini quota group (Antigravity lane) empty?
# headless-gemini-ok: `agy usage` runs no agent turn and spends no quota
#   gemini-quota-probe.sh                 probe `agy usage --json` (GEMINI_QUOTA_GROUP picks the pool)
#   gemini-quota-probe.sh --record "<line>"
set -uo pipefail
if type -P jq >/dev/null 2>&1; then jq() { HOME=/dev/null command jq "$@"; }; fi

if [ "${GEMINI_QUOTA_TEST_MODE:-}" != 1 ]; then
    unset GEMINI_QUOTA_NOW
fi

AGY="${GEMINI_QUOTA_AGY:-agy}"
TMO="${GEMINI_QUOTA_TIMEOUT:-5}"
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

agy_env=()
[ -z "${GEMINI_QUOTA_HOME:-}" ] || agy_env=(env "HOME=$GEMINI_QUOTA_HOME")
# shellcheck source=scripts/lib/himmel-tmp.sh
. "$(dirname "${BASH_SOURCE[0]}")/himmel-tmp.sh" 2>/dev/null || unknown "no-tempfile"
errd="$(himmel_tmp_mkdir gemini-quota-probe)" || unknown "no-tempfile"
errf="$errd/err"
trap 'rm -rf "$errd"' EXIT
raw="$(${agy_env[@]+"${agy_env[@]}"} "$_TIMEOUT_BIN" -k 2 "$TMO" "$AGY" usage --json 2>"$errf")"
agy_rc=$?
case "$raw$(cat "$errf" 2>/dev/null)" in *"Please sign in to view account usage"*) unknown "agy-not-signed-in" ;; esac
[ "$agy_rc" -eq 0 ] || unknown "probe-failed-or-timed-out"

rows="$(jq -r --argjson now "$NOW" --argjson floor "$FLOOR" --arg group "$GROUP" '
  if has("status") and .status != "SUCCESS" then error("status")
  else [(.command.data.groups // .data.groups // .groups // [])[]? | select(.name == $group) | .buckets[]?] as $b
  | if ($b | length) == 0 then error("no-buckets") else $b[] end
  | (.remaining_fraction | if type == "number" then . else error("fraction") end) as $f
  | (if .window == "weekly" or (.id | tostring | endswith("weekly")) then 0 else $floor end) as $stop
  | (try ((.reset_time // "unknown") | sub("\\.[0-9]+"; "") | fromdateiso8601) catch null) as $r0
  | (if $r0 == null and $f <= $stop then error("reset_time") else ($r0 // 0) end) as $r
  | [.id, $f, (.reset_time // "unknown"), $r, (if $f <= $stop and $r > $now then "empty" else "ok" end)] | @tsv
  end' <<<"$raw" 2>/dev/null)" || unknown "unreadable-usage-json"
[ -n "$rows" ] || unknown "unreadable-usage-json"

empty_until=0
while IFS=$'\t' read -r id f reset r st; do
    echo "bucket=$id remaining_fraction=$f reset_time=$reset state=$st"
    [ "$st" = "empty" ] && [ "$r" -gt "$empty_until" ] && empty_until="$r"
done <<<"$rows"

if [ "$empty_until" -gt 0 ]; then echo "$P-EMPTY until=$(iso "$empty_until")"; exit 1; fi
echo "$P-ADMIT"
