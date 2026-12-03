#!/usr/bin/env bash
# usage-cache-producer.sh
#
# Single-writer producer for Claude usage state. Invoked ONCE per statusline
# render (no daemon, no loop, no detached spawn). Reads the Claude Code
# statusline stdin JSON and maintains TWO files:
#
#   A. consumer cache  ($CLAUDE_USAGE_CACHE, default /tmp/claude/statusline-usage-cache.json)
#      himmel schema for cap-guards:
#        {"five_hour":{"utilization":<num>,"resets_at":<str>},
#         "seven_day":{...same...},"extra_usage":{...},"oauth_checked_at":<epoch>}
#      five_hour/seven_day are ALWAYS JSON objects (resume-slot shape guard).
#
#   B. hud snapshot    ($HUD_USAGE_SNAPSHOT, default /tmp/claude/hud-usage-snapshot.json)
#      claude-hud externalUsagePath schema:
#        {"updated_at":<iso>,
#         "five_hour":{"used_percentage":<int 0-100>,"resets_at":<str>},
#         "seven_day":{...same 2 keys...},"balance_label":<str, optional>}
#      five_hour/seven_day carry EXACTLY 2 keys (hud write-throttle enforces it).
#
# Branches:
#   * stdin HAS rate_limits -> mirror them into both files (free, no network).
#   * stdin has NO rate_limits -> query the OAuth seam; fetched primary keys win,
#     with existing five_hour/seven_day fields as fallback for absent keys
#     (so a thin fetch keeps prior reset times and other omitted fields).
#
# Throttle (dual TTL, env-tunable):
#   USAGE_CACHE_TTL (300s) — a fresher consumer cache short-circuits the rates
#                            rewrite (no work when nothing changed).
#   USAGE_OAUTH_TTL (3540s) — the OAuth query is skipped when the cache's
#                             extra_usage (oauth_checked_at) is fresher.
#
# Force-refresh lever: USAGE_FORCE_REFRESH=1 bypasses
# BOTH throttles above for this one invocation, re-deriving now and stamping
# a fresh derived_at. Idempotent (a second forced run just re-derives again)
# and safe to run concurrently with a live statusline — it is the SAME
# single-writer path (same account-pinning gate, same atomic write), just
# with the "nothing changed, skip" shortcuts disabled for one call:
#   USAGE_FORCE_REFRESH=1 bash scripts/statusline/usage-cache-producer.sh <<< '{}'
#
# Parsing idioms (token resolution, curl headers, atomic tmp+mv, stat mtime,
# object-shape guard) are lifted from scripts/statusline/bin/statusline.sh
# (lines 288-427). Statusline must NEVER break: any failure keeps the previous
# cache intact, emits a stderr WARN, and exits 0.
set -u

CACHE_FILE="${CLAUDE_USAGE_CACHE:-/tmp/claude/statusline-usage-cache.json}"
HUD_FILE="${HUD_USAGE_SNAPSHOT:-/tmp/claude/hud-usage-snapshot.json}"
CACHE_TTL="${USAGE_CACHE_TTL:-300}"
OAUTH_TTL="${USAGE_OAUTH_TTL:-3540}"

command -v jq >/dev/null 2>&1 || { echo "WARN usage-cache-producer: jq not found" >&2; exit 0; }

IDLIB="$(cd "$(dirname "$0")" && pwd)/../lib/usage-cache-identity.sh"
if ! { [ -r "$IDLIB" ] && . "$IDLIB"; } 2>/dev/null; then
  current_account_hash() { :; }
fi

now_epoch=$(date +%s 2>/dev/null || echo 0)
iso_now=$(date -u +%Y-%m-%dT%H:%M:%SZ 2>/dev/null)

input=$(cat)

file_mtime() { stat -c %Y "$1" 2>/dev/null || stat -f %m "$1" 2>/dev/null || echo 0; }

write_atomic() {
  local target="$1" content="$2" dir tmp
  dir=$(dirname "$target")
  mkdir -p "$dir" 2>/dev/null
  tmp=$(mktemp "${target}.XXXXXX" 2>/dev/null) || tmp="${target}.$$.tmp"
  if printf '%s\n' "$content" > "$tmp" 2>/dev/null; then
    mv -f "$tmp" "$target" 2>/dev/null || { rm -f "$tmp" 2>/dev/null; return 1; }
  else
    rm -f "$tmp" 2>/dev/null
    return 1
  fi
  return 0
}

write_keys_out() {
  [ -n "${USAGE_PRODUCER_KEYS_OUT:-}" ] || return 0
  local answer="${1:-}" keys
  printf '%s' "$answer" | jq -e 'type=="object"' >/dev/null 2>&1 || answer="{}"
  keys=$(jq -n --argjson a "$answer" --argjson i "$(printf '%s' "$input" | jq -c 'if type=="object" then . else {} end' 2>/dev/null || echo '{}')" '
    def leaves: paths(type != "object" and type != "array") | map(tostring) | join(".");
    [ ($a | leaves),
      ((($i.rate_limits // {}) | if type=="object" then . else {} end) | leaves | "rate_limits." + .) ]
  ' 2>/dev/null)
  [ -n "$keys" ] && write_atomic "$USAGE_PRODUCER_KEYS_OUT" "$keys" || echo "WARN usage-cache-producer: key-path write failed" >&2
  return 0
}

build_hud() {
  local cache="$1" bl="" used limit ex_present
  ex_present=$(printf '%s' "$cache" | jq -r 'if ((.extra_usage // {}) | type=="object") and (((.extra_usage // {}) | length) > 0) then "1" else "" end' 2>/dev/null)
  if [ -n "$ex_present" ]; then
    used=$(printf '%s' "$cache" | jq -r '(.extra_usage.used_credits | tonumber?) // 0' 2>/dev/null)
    limit=$(printf '%s' "$cache" | jq -r '(.extra_usage.monthly_limit | tonumber?) // 0' 2>/dev/null)
    bl=$(awk -v u="${used:-0}" -v l="${limit:-0}" 'BEGIN{printf "$%.2f / $%.2f", u/100, l/100}')
  fi
  printf '%s' "$cache" | jq --arg upd "$iso_now" --arg bl "$bl" '
    (.five_hour // {}) as $fh |
    (.seven_day // {}) as $sd |
    ((($fh.utilization // $fh.used_percentage // 0) | tonumber?) // 0) as $fv |
    ((($sd.utilization // $sd.used_percentage // 0) | tonumber?) // 0) as $sv |
    {
      updated_at: $upd,
      five_hour: {
        used_percentage: ((if $fv < 0 then 0 elif $fv > 100 then 100 else $fv end) | round),
        resets_at: ($fh.resets_at // null)
      },
      seven_day: {
        used_percentage: ((if $sv < 0 then 0 elif $sv > 100 then 100 else $sv end) | round),
        resets_at: ($sd.resets_at // null)
      }
    }
    + (if $bl == "" then {} else { balance_label: $bl } end)
  ' 2>/dev/null
}

session_id=$(printf '%s' "$input" | jq -r '.session_id // empty' 2>/dev/null)
SESSION_MAP_FILE="${CACHE_FILE}.sessions.json"
account_for_session() {
  local sid="$1" mapped hash prevmap newmap lockfile
  if [ -z "$sid" ]; then
    current_account_hash
    return
  fi
  lockfile="${SESSION_MAP_FILE}.lock"
  if command -v flock >/dev/null 2>&1; then
    exec 9>"$lockfile" 2>/dev/null && flock -x 9 2>/dev/null
  fi
  if [ -f "$SESSION_MAP_FILE" ] && jq -e --arg sid "$sid" 'has($sid)' "$SESSION_MAP_FILE" >/dev/null 2>&1; then
    mapped=$(jq -r --arg sid "$sid" '.[$sid]' "$SESSION_MAP_FILE" 2>/dev/null)
    printf '%s' "$mapped"
    exec 9>&- 2>/dev/null
    return
  fi
  hash=$(current_account_hash)
  prevmap="{}"
  if [ -f "$SESSION_MAP_FILE" ]; then
    prevmap=$(cat "$SESSION_MAP_FILE" 2>/dev/null)
    printf '%s' "$prevmap" | jq -e 'type=="object"' >/dev/null 2>&1 || prevmap="{}"
  fi
  newmap=$(printf '%s' "$prevmap" | jq --arg sid "$sid" --arg h "$hash" '.[$sid] = $h' 2>/dev/null)
  [ -n "$newmap" ] && write_atomic "$SESSION_MAP_FILE" "$newmap"
  exec 9>&- 2>/dev/null
  printf '%s' "$hash"
}
account_hash=$(account_for_session "$session_id")
producer_caller=$(printf '%s' "${USAGE_PRODUCER_CALLER:-unknown}" | tr -c 'A-Za-z0-9._/-' '_' | cut -c1-48)
produced_by="${producer_caller:-unknown}:$$"

prev="null"
if [ -f "$CACHE_FILE" ]; then
  prevraw=$(cat "$CACHE_FILE" 2>/dev/null)
  if [ -n "$prevraw" ] && printf '%s' "$prevraw" | jq -e 'type=="object"' >/dev/null 2>&1; then
    prev="$prevraw"
  fi
fi

stdin_five=$(printf '%s' "$input" | jq -r '(.rate_limits.five_hour.utilization // .rate_limits.five_hour.used_percentage // empty) | if type == "number" then tostring else "malformed" end' 2>/dev/null)
stdin_five_reset=$(printf '%s' "$input" | jq -r '.rate_limits.five_hour.resets_at // empty' 2>/dev/null)
stdin_seven=$(printf '%s' "$input" | jq -r '(.rate_limits.seven_day.utilization // .rate_limits.seven_day.used_percentage // empty) | if type == "number" then tostring else "malformed" end' 2>/dev/null)
stdin_seven_reset=$(printf '%s' "$input" | jq -r '.rate_limits.seven_day.resets_at // empty' 2>/dev/null)
stdin_five_present=$(printf '%s' "$input" | jq -r 'if ((.rate_limits | type) == "object") and (.rate_limits.five_hour | if type == "null" then true elif type == "object" then (.utilization == null and .used_percentage == null) else false end) then "1" else "" end' 2>/dev/null)

if [ -n "$stdin_five" ] || [ -n "$stdin_seven" ]; then
  write_keys_out ""
  if [ -f "$CACHE_FILE" ] && [ "${USAGE_FORCE_REFRESH:-}" != "1" ]; then
    age=$(( now_epoch - $(file_mtime "$CACHE_FILE") ))
    if [ "$age" -ge 0 ] && [ "$age" -lt "$CACHE_TTL" ]; then
      exit 0
    fi
  fi

  prev_account=$(printf '%s' "$prev" | jq -r '.account // empty' 2>/dev/null)
  if [ -n "$prev_account" ] && [ -n "$account_hash" ] && [ "$prev_account" != "$account_hash" ]; then
    echo "WARN usage-cache-producer: overwriting a cache stamped by a different account (prev=$prev_account new=$account_hash)" >&2
  fi

  new_cache=$(jq -n --argjson prev "$prev" --argjson ts "$now_epoch" \
    --arg fh "$stdin_five" --arg fhr "$stdin_five_reset" \
    --arg sh "$stdin_seven" --arg shr "$stdin_seven_reset" --arg fhp "$stdin_five_present" \
    --arg acct "$account_hash" --arg pby "$produced_by" '
    ($prev // {}) as $p |
    (($p.account // "") != $acct and $acct != "") as $mismatch |
    (if $mismatch then {} else $p end) as $carry |
    (if $fh == "" then null else ($fh | tonumber? // null) end) as $fhn |
    (if $sh == "" then null else ($sh | tonumber? // null) end) as $shn |
    def okpct: type == "number" and . >= 0 and . <= 100;
    (($fhn != null and ($fhn | okpct)) or ($fh == "" and $fhp == "1")) as $fhGood |
    (($shn != null and ($shn | okpct)) and $fhGood) as $stamp |
    {
      five_hour: (if $fh == "" then (if $stamp then {} else ($carry.five_hour // {}) end)
                  elif $fhn == null then ($carry.five_hour // {})
                  else { utilization: $fhn,
                         resets_at: (if $fhr == "" then null else $fhr end) } end),
      seven_day: (if ($sh == "" or $shn == null) then ($carry.seven_day // {})
                  else { utilization: $shn,
                         resets_at: (if $shr == "" then null else $shr end) } end),
      extra_usage: ($carry.extra_usage // {}),
      oauth_checked_at: ($carry.oauth_checked_at // null),
      account: (if $acct == "" then null else $acct end),
      derived_at: $ts,
      produced_by: $pby
    }
    + (if $stamp then {primaries_refreshed_at: $ts}
       elif ($carry.primaries_refreshed_at != null) then {primaries_refreshed_at: $carry.primaries_refreshed_at}
       else {} end)
    ' 2>/dev/null)

  if [ -z "$new_cache" ]; then
    echo "WARN usage-cache-producer: failed to build cache from stdin rates" >&2
    exit 0
  fi

  hud=$(build_hud "$new_cache")
  if write_atomic "$CACHE_FILE" "$new_cache"; then
    [ -n "$hud" ] && write_atomic "$HUD_FILE" "$hud"
  else
    echo "WARN usage-cache-producer: consumer-cache write failed (rates path)" >&2
  fi
  exit 0
fi

oauth_at=$(printf '%s' "$prev" | jq -r '.oauth_checked_at // empty' 2>/dev/null)
if [ "${USAGE_FORCE_REFRESH:-}" != "1" ] && printf '%s' "$oauth_at" | grep -Eq '^[0-9]+$'; then
  oage=$(( now_epoch - oauth_at ))
  if [ "$oage" -ge 0 ] && [ "$oage" -lt "$OAUTH_TTL" ]; then
    exit 0
  fi
fi

if [ -n "$account_hash" ]; then
  live_account_hash=$(current_account_hash)
  if [ "$live_account_hash" != "$account_hash" ]; then
    echo "WARN usage-cache-producer: on-disk account identity changed since this session's first render; skipping OAuth fetch to avoid mislabeling" >&2
    exit 0
  fi
fi

fetched=""
if [ -n "${USAGE_OAUTH_CMD:-}" ]; then
  fetched=$("$USAGE_OAUTH_CMD" 2>/dev/null)
else
  token="${CLAUDE_CODE_OAUTH_TOKEN:-}"
  if [ -z "$token" ] || [ "$token" = "null" ]; then
    creds="$HOME/.claude/.credentials.json"
    [ -f "$creds" ] && token=$(jq -r '.claudeAiOauth.accessToken // empty' "$creds" 2>/dev/null)
  fi
  if [ -n "$token" ] && [ "$token" != "null" ]; then
    fetched=$(curl -sf --max-time 5 \
      -H "Accept: application/json" \
      -H "Content-Type: application/json" \
      -H "Authorization: Bearer $token" \
      -H "anthropic-beta: oauth-2025-04-20" \
      "https://api.anthropic.com/api/oauth/usage" 2>/dev/null)
  fi
fi

if [ -z "$fetched" ] || ! printf '%s' "$fetched" | jq -e 'type=="object"' >/dev/null 2>&1; then
  echo "WARN usage-cache-producer: usage fetch failed; keeping previous cache" >&2
  exit 0
fi

write_keys_out "$fetched"

if [ -n "$account_hash" ]; then
  live_account_hash=$(current_account_hash)
  if [ "$live_account_hash" != "$account_hash" ]; then
    echo "WARN usage-cache-producer: on-disk account identity changed during the OAuth fetch; discarding the fetched usage to avoid mislabeling" >&2
    exit 0
  fi
fi

prev_account=$(printf '%s' "$prev" | jq -r '.account // empty' 2>/dev/null)
if [ -n "$prev_account" ] && [ -n "$account_hash" ] && [ "$prev_account" != "$account_hash" ]; then
  echo "WARN usage-cache-producer: overwriting a cache stamped by a different account (prev=$prev_account new=$account_hash)" >&2
fi

new_cache=$(jq -n --argjson prev "$prev" --argjson f "$fetched" --argjson ts "$now_epoch" \
  --arg acct "$account_hash" --arg pby "$produced_by" '
  ($prev // {}) as $p |
  (($p.account // "") != $acct and $acct != "") as $mismatch |
  (if $mismatch then {} else $p end) as $carry |
  ($f // {}) as $ff |
  (if (($ff.five_hour.utilization | type) == "number") then $ff.five_hour else null end) as $fh |
  (if (($ff.seven_day.utilization | type) == "number") then $ff.seven_day else null end) as $sd |
  def okpct: type == "number" and . >= 0 and . <= 100;
  ($ff | (.five_hour | if type == "null" then true elif type == "object" then (.utilization == null and .used_percentage == null) else false end)) as $fhEmpty |
  (($sd != null and ($sd.utilization | okpct)) and (($fh != null and ($fh.utilization | okpct)) or $fhEmpty)) as $stamp |
  {
    five_hour:   (if ($stamp and $fhEmpty) then {}
                  else ((if ($carry.five_hour | type) == "object" then $carry.five_hour else {} end) + ($fh // {})) end),
    seven_day:   ((if ($carry.seven_day | type) == "object" then $carry.seven_day else {} end) + ($sd // {})),
    extra_usage: ($ff.extra_usage // $carry.extra_usage // {}),
    oauth_checked_at: $ts,
    account: (if $acct == "" then null else $acct end),
    derived_at: $ts,
    produced_by: $pby
  }
  + (if $stamp then {primaries_refreshed_at: $ts}
     elif ($carry.primaries_refreshed_at != null) then {primaries_refreshed_at: $carry.primaries_refreshed_at}
     else {} end)
  ' 2>/dev/null)

if [ -z "$new_cache" ]; then
  echo "WARN usage-cache-producer: failed to merge fetched usage; keeping previous cache" >&2
  exit 0
fi

hud=$(build_hud "$new_cache")
if write_atomic "$CACHE_FILE" "$new_cache"; then
  [ -n "$hud" ] && write_atomic "$HUD_FILE" "$hud"
else
  echo "WARN usage-cache-producer: consumer-cache write failed (oauth path)" >&2
fi
exit 0
