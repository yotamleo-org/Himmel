#!/usr/bin/env bash
# usage-cache-producer.sh — single-writer producer for Claude usage state, invoked once per statusline render. Reads the statusline stdin JSON; maintains the consumer cache ($CLAUDE_USAGE_CACHE: five_hour/seven_day ALWAYS JSON objects {utilization, resets_at}, plus extra_usage, oauth_checked_at; read by resume-slot's shape guard) and the claude-hud snapshot ($HUD_USAGE_SNAPSHOT: updated_at, five_hour/seven_day with EXACTLY the two keys used_percentage 0-100 and resets_at, optional balance_label; hud's write-throttle enforces it).
# stdin HAS rate_limits: mirror them into both files (no network); NO rate_limits: query the OAuth seam, fetched primary keys win and existing five_hour/seven_day fields fill absent keys; a failed query falls back to the limits T3 Code last read for this login, stamped with T3 Code's read time. Compare weekly resets within one hour modulo whole weeks, ignoring profiles older than seven days or for another login. After a conflict only a T3 majority checked within six hours may replace the cache. Throttles: USAGE_CACHE_TTL (300s) skips an unchanged rewrite, USAGE_OAUTH_TTL (3540s) skips the OAuth query while extra_usage is fresher; USAGE_FORCE_REFRESH=1 bypasses both for one idempotent, concurrency-safe run (same single-writer path, fresh derived_at).
# The statusline must NEVER break: any failure keeps the previous cache intact, emits a stderr WARN and exits 0.
set -u

CACHE_FILE="${CLAUDE_USAGE_CACHE:-/tmp/claude/statusline-usage-cache.json}"
HUD_FILE="${HUD_USAGE_SNAPSHOT:-/tmp/claude/hud-usage-snapshot.json}"
CACHE_TTL="${USAGE_CACHE_TTL:-300}"
OAUTH_TTL="${USAGE_OAUTH_TTL:-3540}"
PROBE_BACKOFF="${USAGE_PROBE_BACKOFF:-300}"
PROBE_BACKOFF_FILE="${CACHE_FILE}.probe-failed"

command -v jq >/dev/null 2>&1 || { echo "WARN usage-cache-producer: jq not found" >&2; exit 0; }

IDLIB="$(cd "$(dirname "$0")" && pwd)/../lib/usage-cache-identity.sh"
# shellcheck source=../lib/flock.sh
. "$(dirname "${BASH_SOURCE[0]}")/../lib/flock.sh" || exit 2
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

probe_usage() {
  node - <<'NODE'
const { spawn } = require("node:child_process");
const { tmpdir } = require("node:os");
const { createInterface } = require("node:readline");
const bin = process.env.CLAUDE_USAGE_PROBE_BIN || process.env.CLAUDE_BIN || "claude";
const timeoutMs = Number(process.env.CLAUDE_USAGE_PROBE_TIMEOUT_MS) > 0 ? Number(process.env.CLAUDE_USAGE_PROBE_TIMEOUT_MS) : 8000;
const args = ["-p", "--input-format", "stream-json", "--output-format", "stream-json", "--verbose", "--no-session-persistence", "--strict-mcp-config", "--mcp-config", '{"mcpServers":{}}', "--settings", '{"disableAllHooks":true}'];
const childEnv = Object.assign({}, process.env, { ENABLE_CLAUDEAI_MCP_SERVERS: "false", CLAUDE_CODE_AUTO_CONNECT_IDE: "0", CLAUDE_CODE_IDE_SKIP_AUTO_INSTALL: "1" });
const ignore = () => {};
let child;
let finished = false;
const finish = (code, out, reason) => {
  if (finished) return;
  finished = true;
  clearTimeout(deadline);
  if (reason) process.stderr.write("claude-usage-probe: " + reason + "\n");
  if (out) process.stdout.write(out + "\n");
  if (child && child.exitCode === null && child.signalCode === null) {
    try { child.stdin.end(); } catch (e) { ignore(e); }
    try { child.kill("SIGTERM"); } catch (e) { ignore(e); }
    const killTimer = setTimeout(() => {
      try { child.kill("SIGKILL"); } catch (e) { ignore(e); }
      process.exit(code);
    }, 1000);
    child.once("exit", () => { clearTimeout(killTimer); process.exit(code); });
  } else {
    process.exit(code);
  }
};
const deadline = setTimeout(() => finish(2, "", "timed out after " + timeoutMs + "ms"), timeoutMs);
const toLimits = (rl) => {
  const out = {};
  if (rl.five_hour !== undefined) out.five_hour = rl.five_hour;
  if (rl.seven_day !== undefined) out.seven_day = rl.seven_day;
  if (Array.isArray(rl.model_scoped)) out.model_scoped = rl.model_scoped.filter((e) => e && typeof e === "object" && typeof e.display_name === "string");
  if (rl.extra_usage && typeof rl.extra_usage === "object") out.extra_usage = rl.extra_usage;
  if (rl.spend && typeof rl.spend === "object") out.spend = rl.spend;
  return out;
};
try {
  child = spawn(bin, args, { stdio: ["pipe", "pipe", "ignore"], cwd: tmpdir(), env: childEnv });
} catch (e) {
  finish(2, "", "spawn failed: " + (e.code || e.message));
}
child.on("error", (e) => finish(2, "", "spawn failed: " + (e.code || e.message)));
child.on("exit", (code, sig) => finish(2, "", "cli exited early (" + (sig || code) + ")"));
child.stdin.on("error", ignore);
const send = (id, request) => child.stdin.write(JSON.stringify({ type: "control_request", request_id: id, request }) + "\n");
createInterface({ input: child.stdout }).on("line", (line) => {
  let msg;
  try { msg = JSON.parse(line); } catch (e) { return ignore(e); }
  if (msg.type !== "control_response" || !msg.response) return;
  const r = msg.response;
  if (r.request_id === "init") {
    if (r.subtype !== "success") return finish(2, "", "initialize refused");
    send("usage", { subtype: "get_usage", skip_behaviors: true });
  } else if (r.request_id === "usage") {
    if (r.subtype !== "success") return finish(2, "", "get_usage refused");
    const body = r.response || {};
    if (body.rate_limits_available !== true || !body.rate_limits || typeof body.rate_limits !== "object") {
      return finish(3, "", body.rate_limits_available === true ? "CLI has no rate limits to report right now" : "rate limits unavailable for this account");
    }
    const limits = toLimits(body.rate_limits);
    const readable = (w) => Boolean(w) && typeof w.utilization === "number";
    if (!readable(limits.five_hour) && !readable(limits.seven_day)) return finish(3, "", "rate limits carried no five_hour/seven_day reading");
    finish(0, JSON.stringify(limits));
  }
});
send("init", { subtype: "initialize" });
NODE
}

JQ_EPOCH='
    def epoch: tostring | if test("^[0-9]+$") then tonumber
      else try (sub("\\.[0-9]+"; "") | sub("\\+00:00$"; "Z") | fromdateiso8601) catch null end;
'

t3_majority_reading() {
  local config="${CLAUDE_ACCOUNT_CONFIG:-${HOME:-}/.claude.json}"
  [ -n "$account_hash" ] || return 0
  jq -cn --slurpfile config "$config" --argjson prev "$prev" --arg acct "$account_hash" --argjson now "$(date +%s)" \
    --arg reason "$probe_reason" --arg conflict "$T3_OTHER_SIGN_IN" "$JQ_EPOCH"'
    def reading: {utilization: .usedPercent, resets_at: (.resetsAt | if type == "string" then sub("\\.[0-9]+Z$"; "+00:00") else null end)};
    ($config[0].oauthAccount | {email: (.emailAddress | strings | ascii_downcase), org: (.organizationUuid | strings)}) as $login
    | (if ($prev.account? // "") == $acct then $prev else {} end) as $prev
    | ($prev.primaries_refreshed_at // 0) as $prev_at
    | [inputs
        | select(.driver == "claudeAgent" and .enabled == true and .auth.status == "authenticated"
            and ((.auth.email // "") | ascii_downcase) == $login.email and .auth.workspaceId == $login.org)
        | .usageLimits | objects
        | (.checkedAt | epoch) as $at
        | {windows, at: (if $at != null and $at <= $now and ($reason != $conflict or $now - $at <= 21600)
              and .unavailable == null and .needsUsageAccess == null
              and any(.windows[]; .id == "seven_day")
              and all(.windows[]; .usedPercent | type == "number" and . >= 0 and . <= 100)
            then $at else 0 end)}]
    | sort_by(-.at) as $entries
    | ($entries[($entries | length) / 2 | floor].at // 0) as $majority_at
    | select(($entries | length) >= 2 and $majority_at > $prev_at)
    | [$entries[] | .at as $at | select($at > 0) | .windows[]
        | select($at >= $majority_at or ((.resetsAt // "" | epoch) // 0) > $now)] | group_by(.id) | map(max_by(.usedPercent)) as $worst
    | ($worst | map({key: .id, value: reading}) | from_entries) as $by_id
    | ($prev.five_hour? // {}) as $held
    | (($held.resets_at // "" | epoch) // ($prev_at + 18000)) as $held_until
    | {at: $majority_at, limits: {
        five_hour: ($by_id.five_hour // (if ($held.utilization | type) == "number" and $held_until > $now
          then $held + {resets_at: ($held_until | todateiso8601 | sub("Z$"; "+00:00"))} else null end)),
        seven_day: $by_id.seven_day,
        model_scoped: [$worst[] | select(.id | startswith("seven_day_")) | {display_name: .label} + reading]}}
  ' "${HOME:-}"/.t3/caches/claudeAgent*.json 2>/dev/null || true
}

T3_OTHER_SIGN_IN="the reading belongs to another sign-in than T3 Code's"
T3_TOO_OLD="T3 Code's figure is too old to tell which sign-in is in use"

t3_sign_in_conflict() {
  local file config="${CLAUDE_ACCOUNT_CONFIG:-${HOME:-}/.claude.json}"
  for file in "${HOME:-}"/.t3/caches/claudeAgent*.json; do
    jq -c --slurpfile config "$config" '
      $config[0].oauthAccount as $login
      | select(.driver == "claudeAgent" and .enabled == true and .auth.status == "authenticated"
          and (.auth.email | strings | ascii_downcase) == ($login.emailAddress | strings | ascii_downcase)
          and .auth.workspaceId == ($login.organizationUuid | strings))
      | .usageLimits | objects | select(.unavailable == null and .needsUsageAccess == null)
      | .checkedAt as $at | .windows[]?
      | select(.id == "seven_day" and (.usedPercent | type == "number" and . >= 0 and . <= 100))
      | {at: $at, end: .resetsAt}' "$file" 2>/dev/null
  done | jq -rs --argjson reading "$1" --argjson now "$(date +%s)" --arg other "$T3_OTHER_SIGN_IN" --arg old "$T3_TOO_OLD" "$JQ_EPOCH"'
    def same($a; $b): ((($a - $b) | fabs) % 604800) as $d | $d <= 3600 or $d >= 601200;
    ($reading.seven_day.resets_at? // null | epoch) as $ours
    | [.[] | {at: (.at | epoch), end: (.end | epoch)}
        | select(.at != null and .end != null and .at <= $now and $now - .at <= 604800)] as $seen
    | [$seen[] | select($now - .at <= 21600)] as $fresh
    | (if $fresh != [] then $fresh else ($seen | map(.at) | max) as $last | [$seen[] | select(.at == $last)] end) as $counting
    | select($ours != null and $counting != [] and (any($counting[]; same(.end; $ours)) | not))
    | if $fresh != [] then $other else $old end
  ' 2>/dev/null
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
  if command -v himmel_flock >/dev/null 2>&1; then
    exec 9>"$lockfile" 2>/dev/null && himmel_flock -x 9 2>/dev/null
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
producer_caller=$(printf '%s' "${USAGE_PRODUCER_CALLER:-unknown}" | tr -c 'A-Za-z0-9._/-' '_' | cut -c1-48)
produced_by="${producer_caller:-unknown}:$$"

load_prev() {
  local prevraw
  prev="null"
  if [ -f "$CACHE_FILE" ]; then
    prevraw=$(cat "$CACHE_FILE" 2>/dev/null)
    if [ -n "$prevraw" ] && printf '%s' "$prevraw" | jq -e 'type=="object"' >/dev/null 2>&1; then
      prev="$prevraw"
    fi
  fi
}
load_prev

stdin_five=$(printf '%s' "$input" | jq -r '(.rate_limits.five_hour.utilization // .rate_limits.five_hour.used_percentage // empty) | if type == "number" then tostring else "malformed" end' 2>/dev/null)
stdin_five_reset=$(printf '%s' "$input" | jq -r '.rate_limits.five_hour.resets_at // empty' 2>/dev/null)
stdin_seven=$(printf '%s' "$input" | jq -r '(.rate_limits.seven_day.utilization // .rate_limits.seven_day.used_percentage // empty) | if type == "number" then tostring else "malformed" end' 2>/dev/null)
stdin_seven_reset=$(printf '%s' "$input" | jq -r '.rate_limits.seven_day.resets_at // empty' 2>/dev/null)
stdin_five_present=$(printf '%s' "$input" | jq -r 'if ((.rate_limits | type) == "object") and (.rate_limits.five_hour | if type == "null" then true elif type == "object" then (.utilization == null and .used_percentage == null) else false end) then "1" else "" end' 2>/dev/null)

account_hash=""
if [ "${USAGE_FORCE_REFRESH:-}" = "1" ] && [ -z "$stdin_five$stdin_seven" ]; then
  account_hash=$(current_account_hash)
fi
[ -n "$account_hash" ] || account_hash=$(account_for_session "$session_id")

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
      model_scoped: ($carry.model_scoped // []),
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
probe_reason=""
failure=""
if [ "${USAGE_FORCE_REFRESH:-}" != "1" ] && [ -z "${USAGE_OAUTH_CMD:-}" ] && [ -f "$PROBE_BACKOFF_FILE" ]; then
  bage=$(( now_epoch - $(file_mtime "$PROBE_BACKOFF_FILE") ))
  if [ "$bage" -ge 0 ] && [ "$bage" -lt "$PROBE_BACKOFF" ]; then
    probe_reason=$(head -n 1 "$PROBE_BACKOFF_FILE" 2>/dev/null | tr -cd '[:print:]' | cut -c1-160)
    failure="usage probe failed ${bage}s ago${probe_reason:+ ($probe_reason)}; backing off ${PROBE_BACKOFF}s"
  fi
fi
if [ -n "${USAGE_OAUTH_CMD:-}" ]; then
  fetched=$("$USAGE_OAUTH_CMD" 2>/dev/null)
elif [ -z "$failure" ] && command -v node >/dev/null 2>&1; then
  probe_err_file=""
  [ -n "${TMPDIR:-}" ] && { probe_err_file=$(mktemp "${TMPDIR%/}/usage-probe-err.XXXXXX" 2>/dev/null) || probe_err_file=""; }
  if [ -n "$probe_err_file" ]; then
    fetched=$(probe_usage 2>"$probe_err_file")
    probe_reason=$(grep -m1 '^claude-usage-probe: ' "$probe_err_file" 2>/dev/null | tr -cd '[:print:]' | cut -c1-160)
    rm -f "$probe_err_file" 2>/dev/null
  else
    fetched=$(probe_usage 2>/dev/null)
  fi
  if [ -n "$fetched" ]; then
    rm -f "$PROBE_BACKOFF_FILE" 2>/dev/null
  else
    printf '%s\n' "$probe_reason" > "$PROBE_BACKOFF_FILE" 2>/dev/null
  fi
fi

if [ -n "$fetched" ] && printf '%s' "$fetched" | jq -e 'type=="object"' >/dev/null 2>&1; then
  conflict=$(t3_sign_in_conflict "$fetched")
  if [ -n "$conflict" ]; then
    fetched=""
    probe_reason="$conflict"
    failure="$conflict"
    [ -n "${USAGE_OAUTH_CMD:-}" ] || printf '%s\n' "$conflict" > "$PROBE_BACKOFF_FILE" 2>/dev/null
  fi
fi

primaries_at="$now_epoch"
oauth_checked_at="$now_epoch"
if [ -z "$fetched" ] || ! printf '%s' "$fetched" | jq -e 'type=="object"' >/dev/null 2>&1; then
  [ -n "$failure" ] || failure="usage fetch failed${probe_reason:+ ($probe_reason)}"
  t3=""
  if [ -z "${USAGE_OAUTH_CMD:-}" ] && [ "$probe_reason" != "$T3_TOO_OLD" ]; then
    load_prev
    t3=$(t3_majority_reading)
  fi
  if [ -z "$t3" ]; then
    echo "WARN usage-cache-producer: $failure; keeping previous cache" >&2
    exit 0
  fi
  fetched=$(printf '%s' "$t3" | jq -c .limits)
  primaries_at=$(printf '%s' "$t3" | jq -r .at)
  oauth_checked_at=null
  echo "WARN usage-cache-producer: $failure; using the T3 Code reading of $(( now_epoch - primaries_at ))s ago" >&2
else
  write_keys_out "$fetched"
fi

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
  --argjson primaries_at "$primaries_at" --argjson oauth_checked_at "$oauth_checked_at" --arg acct "$account_hash" --arg pby "$produced_by" '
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
    model_scoped: ($ff.model_scoped // $carry.model_scoped // []),
    oauth_checked_at: ($oauth_checked_at // $carry.oauth_checked_at // null),
    account: (if $acct == "" then null else $acct end),
    derived_at: $ts,
    produced_by: $pby
  }
  + (if $stamp then {primaries_refreshed_at: $primaries_at}
     elif ($carry.primaries_refreshed_at != null) then {primaries_refreshed_at: $carry.primaries_refreshed_at}
     else {} end)
  ' 2>/dev/null)

if [ -z "$new_cache" ]; then
  echo "WARN usage-cache-producer: failed to merge fetched usage; keeping previous cache" >&2
  exit 0
fi

printf '%s' "$new_cache" | jq -e --argjson ts "$primaries_at" '.primaries_refreshed_at == $ts' >/dev/null 2>&1 || echo "WARN usage-cache-producer: fetched usage carried no valid five_hour/seven_day pair (missing or out of range); primaries_refreshed_at not advanced" >&2

hud=$(build_hud "$new_cache")
if write_atomic "$CACHE_FILE" "$new_cache"; then
  [ -n "$hud" ] && write_atomic "$HUD_FILE" "$hud"
else
  echo "WARN usage-cache-producer: consumer-cache write failed (oauth path)" >&2
fi
exit 0
